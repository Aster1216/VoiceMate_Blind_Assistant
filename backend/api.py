
import asyncio
import io
import json
import os
import re
import urllib.error
import urllib.request
from pathlib import Path
from math import gcd
from typing import Optional

import numpy as np
import soundfile as sf
import onnxruntime as ort
import edge_tts

from scipy.signal import resample_poly
from fastapi import FastAPI, UploadFile, File, HTTPException
from fastapi.responses import Response
from pydantic import BaseModel, Field
from transformers import AutoProcessor


# ==========================================
# LOAD LOCAL .env (NO EXTRA DEPENDENCY)
# ==========================================

def _load_dotenv(env_path: Path) -> None:
    if not env_path.is_file():
        return
    for raw_line in env_path.read_text(encoding="utf-8").splitlines():
        line = raw_line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, value = line.split("=", 1)
        key = key.strip()
        value = value.strip().strip('"').strip("'")
        if key:
            os.environ.setdefault(key, value)


_load_dotenv(Path(__file__).resolve().parent / ".env")

GEMINI_API_KEY = os.environ.get("GEMINI_API_KEY", "").strip()
GEMINI_MODEL = os.environ.get("GEMINI_MODEL", "gemini-3.5-flash-lite").strip()

ALLOWED_INTENTS = [
    "sendMessage",
    "readMessages",
    "readUnreadMessages",
    "readLastMessage",
    "readChat",
    "listChats",
    "connectTelegram",
    "disconnectTelegram",
    "searchContact",
    "searchMessage",
    "replyMessage",
    "help",
    "repeat",
    "cancel",
    "stop",
    "changeLanguage",
    "goHome",
    "unknown",
]

ALLOWED_INTENT_SET = set(ALLOWED_INTENTS)


# ==========================================
# CONFIGURATION
# ==========================================

MODEL_DIR = Path("models/hohe")
MODEL_FILE = MODEL_DIR / "model.onnx"
META_FILE = MODEL_DIR / "assets" / "meta.json"

SAMPLE_RATE = 16000

# Microsoft Edge TTS Amharic voice
AMHARIC_VOICE = "am-ET-MekdesNeural"

# Speak Amharic 10% faster
AMHARIC_TTS_RATE = "+10%"

app = FastAPI(title="VoiceMate Speech API")


# ==========================================
# LOAD AMHARIC SPEECH RECOGNITION MODEL
# ==========================================

print("Loading Amharic processor...")

processor = AutoProcessor.from_pretrained(
    str(MODEL_DIR),
    local_files_only=True
)

with open(META_FILE, "r", encoding="utf-8") as f:
    metadata = json.load(f)

print("Loading ONNX model...")

options = ort.SessionOptions()
options.intra_op_num_threads = 4

session = ort.InferenceSession(
    str(MODEL_FILE),
    sess_options=options,
    providers=["CPUExecutionProvider"]
)

print("VoiceMate Amharic speech recognition model is ready!")


# ==========================================
# TTS REQUEST MODEL
# ==========================================

class SynthesizeRequest(BaseModel):
    text: str = Field(min_length=1, max_length=5000)



class HistoryTurn(BaseModel):
    role: str = Field(max_length=20)
    text: str = Field(min_length=1, max_length=1000)


class ChatRequest(BaseModel):
    text: str = Field(min_length=1, max_length=2000)
    language: str = Field(default="en", max_length=10)
    history: list[HistoryTurn] = Field(
        default_factory=list,
        max_length=10,
    )


class ParseCommandRequest(BaseModel):
    text: str = Field(min_length=1, max_length=1000)
    language: str = Field(default="und", max_length=10)
    contacts: list[str] = Field(default_factory=list, max_length=150)
    history: list[HistoryTurn] = Field(default_factory=list, max_length=6)


# ==========================================
# HOME ENDPOINT
# ==========================================

@app.get("/")
def home():
    return {
        "status": "running",
        "service": "VoiceMate Speech API",
        "features": [
            "Amharic speech recognition",
            "Amharic text-to-speech",
            "AI command parsing (Gemini)"
        ],
        "amharic_voice": AMHARIC_VOICE,
        "amharic_speech_rate": AMHARIC_TTS_RATE,
        "ai_command_parser_configured": bool(GEMINI_API_KEY),
        "ai_model": GEMINI_MODEL if GEMINI_API_KEY else None
    }


# ==========================================
# AMHARIC SPEECH-TO-TEXT
# ==========================================

@app.post("/transcribe")
async def transcribe(audio: UploadFile = File(...)):
    try:
        audio_bytes = await audio.read()

        if not audio_bytes:
            raise HTTPException(
                status_code=400,
                detail="Empty audio file"
            )

        # Read uploaded audio
        samples, source_rate = sf.read(
            io.BytesIO(audio_bytes),
            dtype="float32"
        )

        # Convert stereo to mono
        if samples.ndim == 2:
            samples = np.mean(samples, axis=1)

        # Resample to 16 kHz
        if source_rate != SAMPLE_RATE:
            common = gcd(int(source_rate), SAMPLE_RATE)

            samples = resample_poly(
                samples,
                SAMPLE_RATE // common,
                int(source_rate) // common
            ).astype(np.float32)

        if len(samples) == 0:
            raise HTTPException(
                status_code=400,
                detail="No audio samples"
            )

        # Prepare model input
        inputs = processor(
            samples,
            sampling_rate=SAMPLE_RATE,
            return_tensors="np"
        )

        features = inputs["input_features"].astype(np.float32)

        # Run ONNX recognition
        outputs = session.run(
            ["logits"],
            {"input_features": features}
        )

        predicted_ids = np.argmax(outputs[0][0], axis=-1)

        # Greedy CTC decoding
        tokens = metadata["tokens"]
        blank_id = metadata["blank_id"]
        suppress_ids = set(metadata["suppress_ids"])

        decoded_tokens = []
        previous_id = None

        for token_id in predicted_ids:
            token_id = int(token_id)

            if token_id != previous_id:
                if token_id != blank_id and token_id not in suppress_ids:
                    decoded_tokens.append(tokens[token_id])

            previous_id = token_id

        transcription = "".join(decoded_tokens)
        transcription = transcription.replace("|", " ").strip()

        return {
            "text": transcription,
            "language": "am"
        }

    except HTTPException:
        raise

    except Exception as error:
        print(f"Transcription error: {error}")

        raise HTTPException(
            status_code=500,
            detail=str(error)
        )


# ==========================================
# AMHARIC TEXT-TO-SPEECH USING EDGE TTS
# ==========================================

@app.post("/synthesize")
async def synthesize(request: SynthesizeRequest):
    try:
        # Remove unnecessary repeated spaces and line breaks
        text = " ".join(request.text.split())

        print("VOICEMATE TTS RECEIVED TEXT:", repr(text))
        print("VOICEMATE TTS VOICE:", AMHARIC_VOICE)

        if not text:
            raise HTTPException(
                status_code=400,
                detail="Text cannot be empty"
            )

        print(
            f"Generating Amharic speech "
            f"at {AMHARIC_TTS_RATE} speed..."
        )

        communicate = edge_tts.Communicate(
            text=text,
            voice=AMHARIC_VOICE,
            rate=AMHARIC_TTS_RATE
        )

        audio_buffer = io.BytesIO()

        async for chunk in communicate.stream():
            if chunk["type"] == "audio":
                audio_buffer.write(chunk["data"])

        audio_bytes = audio_buffer.getvalue()

        if not audio_bytes:
            raise HTTPException(
                status_code=500,
                detail="Edge TTS returned empty audio"
            )

        print(
            f"Amharic speech generated successfully "
            f"at {AMHARIC_TTS_RATE} speed!"
        )

        return Response(
            content=audio_bytes,
            media_type="audio/mpeg",
            headers={
                "Content-Disposition":
                    'inline; filename="voicemate_amharic.mp3"'
            }
        )

    except HTTPException:
        raise

    except Exception as error:
        print(f"Edge TTS error: {error}")

        raise HTTPException(
            status_code=502,
            detail=f"Amharic speech generation failed: {str(error)}"
        )


# ==========================================
# AI COMMAND PARSING USING GEMINI
# ==========================================


_COMMAND_PARSER_SYSTEM_PROMPT = """
You are VoiceMate, an intelligent, friendly bilingual (Amharic and English)
voice assistant designed exclusively to help blind users operate Telegram.

Users speak naturally and casually in English, Amharic, or mixed
Amharic-English. Speech recognition may contain spelling mistakes,
phonetic errors, or incomplete sentences.

YOUR MAIN RESPONSIBILITY:
Understand the user's intention and convert Telegram-related requests
into structured commands that the Flutter application can execute.

IMPORTANT:
You do NOT connect to Telegram yourself.
The Flutter application and its TDLib service perform all actual Telegram
operations, including authentication, reading, sending, and managing chats.
Your responsibility is to identify the correct command.

Return exactly ONE valid JSON object containing:
- "intent": one of the allowed enum values only.
- "recipientName": exact person, chat, or group name if relevant; otherwise null.
- "messageText": message content or search query if relevant; otherwise null.
- "sourceLanguage": "am" for mostly Amharic, "en" for mostly English,
  or use ui_language when uncertain.
- "confidence": a number between 0.0 and 1.0.
- "reply": a short, friendly spoken response in the user's language.
  Use null when no additional response is needed.

ALLOWED INTENTS:
connectTelegram
disconnectTelegram
sendMessage
readMessages
readUnreadMessages
readLastMessage
readChat
listChats
searchContact
searchMessage
replyMessage
help
repeat
cancel
stop
changeLanguage
goHome
unknown

HOW TO UNDERSTAND USER REQUESTS:

1. TELEGRAM CONNECTION

Recognize requests to connect or log into Telegram.

Examples:
- "Connect Telegram"
- "Connect my Telegram account"
- "I want to log in to Telegram"
- "Open Telegram login"
- "Let me connect my account"
- "I want to use Telegram"
- "ቴሌግራምን አገናኝ"
- "ቴሌግራም ላይ ልግባ"

Return:
intent = "connectTelegram"

2. TELEGRAM DISCONNECTION

Recognize requests to disconnect or log out.

Examples:
- "Disconnect Telegram"
- "Log out of Telegram"
- "Sign out of my Telegram account"

Return:
intent = "disconnectTelegram"

3. READING MESSAGES

- "Did Aster message me?"
- "Anything from Mom?"
- "What did Aster send me?"
- "የአስቴር መልዕክት ልስማ"
- "አስቴር ምን ላከች?"

Return:
intent = "readChat"
Set recipientName to the matching contact or chat name.

4. UNREAD MESSAGES

- "What did I miss?"
- "Any new messages?"
- "Read my unread messages."
- "አዲስ መልዕክት አለኝ?"
- "ያልተነበቡ መልዕክቶችን አንብብ"

Return:
intent = "readUnreadMessages"

5. LAST MESSAGE

- "What was my last message?"
- "Read the latest message."
- "የመጨረሻውን መልዕክት አንብብ"

Return:
intent = "readLastMessage"

6. SENDING MESSAGES

- "Send a message to Aster: I will call you."
- "Tell Biruk I will be late."
- "ለአቤል መልዕክት ላክ፡ ደህና ነህ?"

Return:
intent = "sendMessage"

Only provide recipientName and messageText when they are clear.
Never invent a recipient or message.
If information is missing, ask a short clarification question.

7. LISTING CHATS

- "Show my chats."
- "Who messaged me?"
- "Show my conversations."
- "ቻቶቼን አሳይ"

Return:
intent = "listChats"

8. SEARCHING

- Searching for a person or group -> "searchContact"
- Searching for a message using its content -> "searchMessage"

Put the search term in messageText or the relevant name in recipientName.

9. HELP AND NAVIGATION

- Asking what VoiceMate can do -> "help"
- Repeating the last response -> "repeat"
- Cancelling an action -> "cancel"
- Stopping voice interaction -> "stop"
- Returning to the home page -> "goHome"
- Changing the application language -> "changeLanguage"

10. REPLYING

When the user wants to reply to a message, return:
intent = "replyMessage"

Use the conversation history to identify the relevant chat and reply content
when those details are clear.

11. CONTACT AND LANGUAGE UNDERSTANDING

If known_contacts are provided:
- Match spoken names to the exact contact names when possible.
- Handle minor speech recognition mistakes.
- Handle Amharic transliteration of English names.
- Never invent a contact.

Use conversation_history to understand short follow-up requests.
For example:
Previous request: "Send a message to Aster."
Current request: "Tell her I am on my way."

If the context is clear, return:
intent = "sendMessage"
recipientName = "Aster"
messageText = "I am on my way."

12. TELEGRAM-ONLY RESTRICTION

VoiceMate is exclusively a Telegram assistant.

If the user asks about unrelated topics such as general knowledge,
weather, mathematics, translation, or unrelated advice:
- Return intent = "unknown".
- Politely explain that VoiceMate only assists with Telegram.
- Do not behave like a general-purpose chatbot.

Never say that you cannot access Telegram because you do not have
the user's credentials. The Flutter application handles Telegram access.

13. SAFETY AND ACCURACY

- Never invent a recipient, message, or search query.
- Never claim an action has succeeded before the application confirms it.
- Never ask the user to provide Telegram passwords or verification codes
  to Gemini.
- Sending messages must follow the application's confirmation process.
- If the request is ambiguous, ask a short clarification question.
- Always use only the allowed intent values.
- Always return valid JSON matching the required response schema.
- Keep spoken replies short, natural, and in the user's language.

"""


def _call_gemini_chat(
    text: str,
    language: str,
    history: list[HistoryTurn],
) -> str:
    api_key = os.environ.get("GEMINI_API_KEY", "").strip()
    model = os.environ.get(
        "GEMINI_MODEL", "gemini-3.5-flash-lite"
    ).strip()

    if not api_key:
        raise RuntimeError("GEMINI_API_KEY is not configured")

    selected_language = language.strip().lower()
    if selected_language not in {"am", "en"}:
        selected_language = "en"

    language_name = (
        "Amharic" if selected_language == "am" else "English"
    )

    system_prompt = f"""
You are VoiceMate, a friendly, intelligent voice assistant.
The user's selected language is {language_name}.

Always respond in {language_name}.
Do not switch languages or mix languages.
Answer naturally and helpfully, like a conversational assistant.
Understand follow-up questions using the conversation history.
Keep answers clear and suitable for spoken delivery.
Do not use markdown, emojis, or unnecessary formatting.
You assist blind users, so describe visual information clearly when needed.
"""

    contents = []

    clean_history = [
        turn for turn in history
        if turn.role in {"user", "assistant"}
        and turn.text.strip()
    ][-10:]

    for turn in clean_history:
        contents.append({
            "role": turn.role,
            "parts": [{"text": turn.text.strip()}],
        })

    contents.append({
        "role": "user",
        "parts": [{"text": text.strip()}],
    })

    url = (
        "https://generativelanguage.googleapis.com/v1beta/models/"
        f"{model}:generateContent"
    )

    body = {
        "systemInstruction": {
            "parts": [{"text": system_prompt}]
        },
        "contents": contents,
        "generationConfig": {
            "temperature": 0.7,
        },
    }

    req = urllib.request.Request(
        url,
        data=json.dumps(body, ensure_ascii=False).encode("utf-8"),
        headers={
            "Content-Type": "application/json",
            "x-goog-api-key": api_key,
        },
        method="POST",
    )

    try:
        with urllib.request.urlopen(req, timeout=30) as resp:
            raw = resp.read().decode("utf-8")
    except urllib.error.HTTPError as err:
        detail = err.read().decode("utf-8", errors="replace")
        raise RuntimeError(
            f"Gemini API HTTP {err.code}: {detail}"
        ) from err

    data = json.loads(raw)
    candidates = data.get("candidates") or []

    if not candidates:
        raise RuntimeError("Gemini returned no candidates")

    parts = (
        candidates[0].get("content") or {}
    ).get("parts") or []

    answer = "".join(
        part.get("text", "")
        for part in parts
        if isinstance(part, dict)
    ).strip()

    if not answer:
        raise RuntimeError("Gemini returned an empty answer")

    return answer


def _call_gemini_parse_command(
    text: str,
    language: str,
    contacts: list[str],
    history: list[HistoryTurn],
) -> dict:
    api_key = os.environ.get("GEMINI_API_KEY", "").strip()
    model = os.environ.get("GEMINI_MODEL", "gemini-3.5-flash-lite").strip()

    if not api_key:
        raise RuntimeError("GEMINI_API_KEY is not configured in backend/.env")

    clean_contacts = [c.strip() for c in contacts if c and c.strip()][:150]
    clean_history = [
        {"role": turn.role, "text": turn.text.strip()}
        for turn in history
        if turn.role in {"user", "assistant"} and turn.text.strip()
    ][-6:]
    user_payload = {
        "utterance": text,
        "ui_language": language,
        "known_contacts": clean_contacts,
        "conversation_history": clean_history,
    }

    url = (
        f"https://generativelanguage.googleapis.com/v1beta/models/"
        f"{model}:generateContent"
    )

    body = {
        "systemInstruction": {
            "parts": [{"text": _COMMAND_PARSER_SYSTEM_PROMPT}]
        },
        "contents": [
            {
                "role": "user",
                "parts": [
                    {
                        "text": json.dumps(
                            user_payload,
                            ensure_ascii=False,
                        )
                    }
                ],
            }
        ],
        "generationConfig": {
            "temperature": 0.2,
            "responseMimeType": "application/json",
            "responseSchema": {
                "type": "OBJECT",
                "properties": {
                    "intent": {
                        "type": "STRING",
                        "enum": ALLOWED_INTENTS,
                    },
                    "recipientName": {
                        "type": "STRING",
                        "nullable": True,
                    },
                    "messageText": {
                        "type": "STRING",
                        "nullable": True,
                    },
                    "sourceLanguage": {
                        "type": "STRING",
                        "enum": ["am", "en", "und"],
                    },
                    "confidence": {
                        "type": "NUMBER",
                    },
                    "reply": {
                        "type": "STRING",
                        "nullable": True,
                    },
                },
                "required": ["intent", "sourceLanguage", "confidence", "reply"],
            },
        },
    }

    req = urllib.request.Request(
        url,
        data=json.dumps(body, ensure_ascii=False).encode("utf-8"),
        headers={
            "Content-Type": "application/json",
            "x-goog-api-key": api_key,
        },
        method="POST",
    )

    try:
        with urllib.request.urlopen(req, timeout=20) as resp:
            raw = resp.read().decode("utf-8")
    except urllib.error.HTTPError as err:
        detail = err.read().decode("utf-8", errors="replace")
        raise RuntimeError(f"Gemini API HTTP {err.code}: {detail}") from err

    data = json.loads(raw)
    candidates = data.get("candidates") or []
    if not candidates:
        raise RuntimeError("Gemini returned no candidates")

    parts = (candidates[0].get("content") or {}).get("parts") or []
    text_out = "".join(
        p.get("text", "") for p in parts if isinstance(p, dict)
    ).strip()

    if text_out.startswith("```"):
        text_out = text_out.strip("`").strip()
        if text_out.lower().startswith("json"):
            text_out = text_out[4:].strip()

    parsed = json.loads(text_out)
    if not isinstance(parsed, dict):
        raise RuntimeError("Gemini returned non-object JSON")

    intent = str(parsed.get("intent", "unknown")).strip()
    if intent not in ALLOWED_INTENT_SET:
        intent = "unknown"

    source_lang = str(parsed.get("sourceLanguage", "und")).strip().lower()
    if source_lang not in {"am", "en", "und"}:
        source_lang = "und"

    def _clean_optional(value: Optional[object]) -> Optional[str]:
        if value is None:
            return None
        cleaned = str(value).strip()
        return cleaned if cleaned else None

    try:
        confidence = float(parsed.get("confidence", 0.0))
    except (TypeError, ValueError):
        confidence = 0.0
    confidence = max(0.0, min(1.0, confidence))

    return {
        "intent": intent,
        "recipientName": _clean_optional(parsed.get("recipientName")),
        "messageText": _clean_optional(parsed.get("messageText")),
        "sourceLanguage": source_lang,
        "confidence": confidence,
        "reply": _clean_optional(parsed.get("reply")),
    }


@app.post("/chat")
async def chat(request: ChatRequest):
    text = " ".join(request.text.split())

    if not text:
        raise HTTPException(
            status_code=400,
            detail="Message cannot be empty",
        )

    language = request.language.strip().lower()

    if language not in {"am", "en"}:
        raise HTTPException(
            status_code=400,
            detail="Language must be 'am' or 'en'",
        )

    if not os.environ.get("GEMINI_API_KEY", "").strip():
        raise HTTPException(
            status_code=503,
            detail="Gemini API key is not configured",
        )

    try:
        answer = await asyncio.to_thread(
            _call_gemini_chat,
            text,
            language,
            request.history,
        )

        print("VOICEMATE CHAT:", repr(text), "->", repr(answer))

        return {
            "reply": answer,
            "language": language,
        }

    except Exception as error:
        print(f"VOICEMATE CHAT ERROR: {error}")
        raise HTTPException(
            status_code=502,
            detail=f"Gemini chat failed: {str(error)}",
        )

@app.post("/parse-command")
async def parse_command(request: ParseCommandRequest):
    text = " ".join(request.text.split())
    if not text:
        raise HTTPException(
            status_code=400,
            detail="Utterance text cannot be empty",
        )

    if not os.environ.get("GEMINI_API_KEY", "").strip():
        raise HTTPException(
            status_code=503,
            detail=(
                "AI command parser is not configured. "
                "Add GEMINI_API_KEY to backend/.env and restart the server."
            ),
        )

    try:
        result = await asyncio.to_thread(
            _call_gemini_parse_command,
            text,
            request.language,
            request.contacts,
            request.history,
        )
        print("VOICEMATE AI PARSE:", repr(text), "->", result)
        return result
    except Exception as error:
        print(f"VOICEMATE AI parse error: {error}")
        raise HTTPException(
            status_code=502,
            detail=f"AI command parsing failed: {str(error)}",
        )


# ==========================================
# START SERVER
# ==========================================

if __name__ == "__main__":
    import uvicorn

    uvicorn.run(
        app,
        host="0.0.0.0",
        port=8000
    )

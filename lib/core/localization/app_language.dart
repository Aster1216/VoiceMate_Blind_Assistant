enum AppLanguage { amharic, english }

extension AppLanguageCode on AppLanguage {
  String get code => this == AppLanguage.amharic ? 'am' : 'en';
}

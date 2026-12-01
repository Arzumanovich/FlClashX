/// What a node's country looks like from inside: its main Windows time zone
/// and its language tag, for the time zone and language that follow the node
/// (Windows app routing, lib/manager/app_routing_manager.dart).
class NodeLocale {
  const NodeLocale(this.timeZone, this.language);

  /// The id tzutil takes (HKLM\...\Time Zones).
  final String timeZone;

  /// A BCP 47 tag Chromium's --lang takes.
  final String language;
}

/// By ISO 3166 country code, upper case. A country with several zones gets
/// the one its capital or its main datacenters keep.
const nodeLocales = <String, NodeLocale>{
  'US': NodeLocale('Eastern Standard Time', 'en-US'),
  'CA': NodeLocale('Eastern Standard Time', 'en-CA'),
  'MX': NodeLocale('Central Standard Time (Mexico)', 'es-MX'),
  'BR': NodeLocale('E. South America Standard Time', 'pt-BR'),
  'AR': NodeLocale('Argentina Standard Time', 'es-AR'),
  'CL': NodeLocale('Pacific SA Standard Time', 'es-CL'),
  'CO': NodeLocale('SA Pacific Standard Time', 'es-CO'),
  'GB': NodeLocale('GMT Standard Time', 'en-GB'),
  'IE': NodeLocale('GMT Standard Time', 'en-IE'),
  'PT': NodeLocale('GMT Standard Time', 'pt-PT'),
  'IS': NodeLocale('Greenwich Standard Time', 'is-IS'),
  'DE': NodeLocale('W. Europe Standard Time', 'de-DE'),
  'NL': NodeLocale('W. Europe Standard Time', 'nl-NL'),
  'AT': NodeLocale('W. Europe Standard Time', 'de-AT'),
  'CH': NodeLocale('W. Europe Standard Time', 'de-CH'),
  'IT': NodeLocale('W. Europe Standard Time', 'it-IT'),
  'SE': NodeLocale('W. Europe Standard Time', 'sv-SE'),
  'NO': NodeLocale('W. Europe Standard Time', 'nb-NO'),
  'LU': NodeLocale('W. Europe Standard Time', 'fr-LU'),
  'FR': NodeLocale('Romance Standard Time', 'fr-FR'),
  'BE': NodeLocale('Romance Standard Time', 'nl-BE'),
  'ES': NodeLocale('Romance Standard Time', 'es-ES'),
  'DK': NodeLocale('Romance Standard Time', 'da-DK'),
  'PL': NodeLocale('Central European Standard Time', 'pl-PL'),
  'CZ': NodeLocale('Central Europe Standard Time', 'cs-CZ'),
  'SK': NodeLocale('Central Europe Standard Time', 'sk-SK'),
  'HU': NodeLocale('Central Europe Standard Time', 'hu-HU'),
  'SI': NodeLocale('Central Europe Standard Time', 'sl-SI'),
  'RS': NodeLocale('Central Europe Standard Time', 'sr-Latn-RS'),
  'HR': NodeLocale('Central European Standard Time', 'hr-HR'),
  'FI': NodeLocale('FLE Standard Time', 'fi-FI'),
  'EE': NodeLocale('FLE Standard Time', 'et-EE'),
  'LV': NodeLocale('FLE Standard Time', 'lv-LV'),
  'LT': NodeLocale('FLE Standard Time', 'lt-LT'),
  'UA': NodeLocale('FLE Standard Time', 'uk-UA'),
  'BG': NodeLocale('FLE Standard Time', 'bg-BG'),
  'RO': NodeLocale('GTB Standard Time', 'ro-RO'),
  'GR': NodeLocale('GTB Standard Time', 'el-GR'),
  'CY': NodeLocale('GTB Standard Time', 'el-CY'),
  'MD': NodeLocale('E. Europe Standard Time', 'ro-MD'),
  'IL': NodeLocale('Israel Standard Time', 'he-IL'),
  'TR': NodeLocale('Turkey Standard Time', 'tr-TR'),
  'RU': NodeLocale('Russian Standard Time', 'ru-RU'),
  'BY': NodeLocale('Belarus Standard Time', 'be-BY'),
  'GE': NodeLocale('Georgian Standard Time', 'ka-GE'),
  'AM': NodeLocale('Caucasus Standard Time', 'hy-AM'),
  'AZ': NodeLocale('Azerbaijan Standard Time', 'az-Latn-AZ'),
  'KZ': NodeLocale('Central Asia Standard Time', 'kk-KZ'),
  'UZ': NodeLocale('West Asia Standard Time', 'uz-Latn-UZ'),
  'KG': NodeLocale('Central Asia Standard Time', 'ky-KG'),
  'AE': NodeLocale('Arabian Standard Time', 'ar-AE'),
  'SA': NodeLocale('Arab Standard Time', 'ar-SA'),
  'QA': NodeLocale('Arab Standard Time', 'ar-QA'),
  'IN': NodeLocale('India Standard Time', 'en-IN'),
  'SG': NodeLocale('Singapore Standard Time', 'en-SG'),
  'MY': NodeLocale('Singapore Standard Time', 'ms-MY'),
  'ID': NodeLocale('SE Asia Standard Time', 'id-ID'),
  'TH': NodeLocale('SE Asia Standard Time', 'th-TH'),
  'VN': NodeLocale('SE Asia Standard Time', 'vi-VN'),
  'HK': NodeLocale('China Standard Time', 'zh-HK'),
  'CN': NodeLocale('China Standard Time', 'zh-CN'),
  'TW': NodeLocale('Taipei Standard Time', 'zh-TW'),
  'PH': NodeLocale('Singapore Standard Time', 'en-PH'),
  'JP': NodeLocale('Tokyo Standard Time', 'ja-JP'),
  'KR': NodeLocale('Korea Standard Time', 'ko-KR'),
  'AU': NodeLocale('AUS Eastern Standard Time', 'en-AU'),
  'NZ': NodeLocale('New Zealand Standard Time', 'en-NZ'),
  'ZA': NodeLocale('South Africa Standard Time', 'en-ZA'),
  'EG': NodeLocale('Egypt Standard Time', 'ar-EG'),
  'NG': NodeLocale('W. Central Africa Standard Time', 'en-NG'),
  'KE': NodeLocale('E. Africa Standard Time', 'en-KE'),
};

/// Every Windows zone a country may keep, for the check that compares the
/// system's with the node's: a node in Los Angeles is fine on Pacific time.
const _extraZones = <String, List<String>>{
  'US': [
    'Central Standard Time',
    'Mountain Standard Time',
    'US Mountain Standard Time',
    'Pacific Standard Time',
    'Alaskan Standard Time',
    'Hawaiian Standard Time',
  ],
  'CA': [
    'Central Standard Time',
    'Mountain Standard Time',
    'Pacific Standard Time',
    'Atlantic Standard Time',
    'Newfoundland Standard Time',
  ],
  'RU': [
    'Kaliningrad Standard Time',
    'Ekaterinburg Standard Time',
    'N. Central Asia Standard Time',
    'North Asia Standard Time',
    'North Asia East Standard Time',
    'Yakutsk Standard Time',
    'Vladivostok Standard Time',
  ],
  'AU': [
    'W. Australia Standard Time',
    'Cen. Australia Standard Time',
    'E. Australia Standard Time',
    'Tasmania Standard Time',
  ],
  'BR': ['Central Brazilian Standard Time', 'SA Eastern Standard Time'],
  'KZ': ['West Asia Standard Time', 'Qyzylorda Standard Time'],
  'MX': ['Pacific Standard Time (Mexico)', 'Mountain Standard Time (Mexico)'],
  'ID': ['Singapore Standard Time', 'Tokyo Standard Time'],
};

NodeLocale? nodeLocaleOf(String country) =>
    nodeLocales[country.trim().toUpperCase()];

/// Whether [timeZone] is one the country keeps; null when the country is
/// not in the table, which the check reports as unknown, not as a mismatch.
bool? timeZoneFits(String country, String timeZone) {
  final code = country.trim().toUpperCase();
  final main = nodeLocales[code];
  if (main == null) {
    return null;
  }
  final zone = timeZone.trim().toLowerCase();
  return main.timeZone.toLowerCase() == zone ||
      (_extraZones[code] ?? const []).any((item) => item.toLowerCase() == zone);
}

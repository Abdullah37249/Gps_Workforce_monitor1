// v10.7: the ONE place the app's server address lives.
//
// The address is chosen when the app is BUILT, never typed anywhere else in the code:
//   development (default):  flutter build apk
//   production:             flutter build apk --dart-define=WF_SERVER=<production host>
// e.g. --dart-define=WF_SERVER=app.example.com (host only: no https://, no path).
//
// After sign-in the server may still move phones to another address with the
// "Mobile API address" setting (/config.network.apiUrl, see WfNetwork.base), with the
// fall-back to this built-in address after 5 minutes of network errors.
class WfServer {
  /// Host name of our server (also used for the "is the internet working" checks).
  static const String host = String.fromEnvironment('WF_SERVER', defaultValue: 'workforce.metaxperts.net');

  /// Mobile API base built into this build: https://<host>/api/v1/mobile
  static const String mobile = 'https://$host/api/v1/mobile';

  /// True when this build talks to the development server.
  static const bool isDevelopment = host == 'workforce.metaxperts.net';
}

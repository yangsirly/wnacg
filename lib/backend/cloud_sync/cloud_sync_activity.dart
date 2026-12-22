/// Process-wide signal that a comic reader route is on screen.
///
/// Automatic cloud uploads stay quiet while this is true. The reader only
/// toggles the counter; it does not import the sync client.
class CloudSyncActivity {
  static int _readers = 0;

  static bool get readerActive => _readers > 0;

  static void enterReader() {
    _readers++;
  }

  static void leaveReader() {
    if (_readers > 0) {
      _readers--;
    }
  }

  static void debugReset() {
    _readers = 0;
  }
}

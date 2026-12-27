/// Bridge between the shell's back handler and a tab page that has inner
/// navigation of its own (currently only the file browser, which walks out of
/// folders one level at a time).
///
/// Why this is needed: with a [ShellRoute] each tab is a single page inside the
/// shell's nested navigator, so `Navigator.maybePop` always lands on the root
/// navigator's shell route. A [PopScope] inside a tab page therefore never
/// receives the system back event. The shell asks this registry first and only
/// falls back to its own behaviour when nobody claims the press.
class ShellBackInterceptors {
  ShellBackInterceptors._();

  static bool Function()? _handler;

  /// Registers the active tab page's handler. Returns true when the handler
  /// consumed the back press and the shell should not do anything else.
  static void register(bool Function() handler) {
    _handler = handler;
  }

  /// Clears the handler, but only if it is still the given one so a freshly
  /// built page is not unregistered by the outgoing one.
  static void unregister(bool Function() handler) {
    if (_handler == handler) _handler = null;
  }

  static bool dispatch() {
    final handler = _handler;
    if (handler == null) return false;
    return handler();
  }
}

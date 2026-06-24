/// Windows taskbar jump list helpers.
///
/// The jump list itself (ViStream, Favorites, Playlists, Watch Later) is
/// registered natively in `windows/runner/jump_list.cpp` via the shell
/// ICustomDestinationList API — that is the only mechanism Windows honors for
/// custom desktop jump lists. This Dart side only interprets the launch
/// argument that a jump-list task passes back to the app.
class TaskbarService {
  /// Processes jump list arguments when the app is launched.
  /// Arg format: --jump-list=page_name
  /// Returns: 'favorites', 'playlists', 'watchlater', or null.
  static String? parseJumpListArg(List<String> args) {
    for (final arg in args) {
      if (arg.startsWith('--jump-list=')) {
        return arg.split('=').last;
      }
    }
    return null;
  }
}

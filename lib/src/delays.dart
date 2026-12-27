/// How long iolite waits before it goes on. Tests make them shorter.
class Delays {
  /// For more changes of the state, before they are published together.
  final Duration state;

  /// For more to delete, before a data key asks for all of it at once.
  final Duration deletion;

  /// For a relay to take a message, before the user is told that it waits.
  final Duration delivery;

  /// For a scheduler to answer.
  final Duration scheduler;

  /// For the other schedulers to answer, once one has the message.
  final Duration otherSchedulers;

  /// For a relay to answer a request to vanish.
  final Duration vanish;

  /// For the file servers to drop the files of the notes of an account that is
  /// deleted.
  final Duration noteFiles;

  /// For a data relay to be asked again whether it still holds what it took.
  final Duration dataRelayCheck;

  /// For a relay that does not answer to come back, before it counts as gone.
  final Duration silentRelay;

  /// The same when no relay of the list answers.
  final Duration silentRelays;

  const Delays({
    this.state = const Duration(seconds: 2),
    this.deletion = const Duration(seconds: 5),
    this.delivery = const Duration(seconds: 3),
    this.scheduler = const Duration(seconds: 15),
    this.otherSchedulers = const Duration(seconds: 3),
    this.vanish = const Duration(seconds: 8),
    this.noteFiles = const Duration(seconds: 20),
    this.dataRelayCheck = const Duration(days: 7),
    this.silentRelay = const Duration(days: 3),
    this.silentRelays = const Duration(days: 1),
  });
}

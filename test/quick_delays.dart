import 'package:iolite/src/delays.dart';

/// Shorter than those of the app, and still long enough for a relay of this
/// machine to answer while other tests keep it busy.
const quickDelays = Delays(
  state: Duration(milliseconds: 100),
  deletion: Duration(milliseconds: 250),
  delivery: Duration(milliseconds: 500),
  scheduler: Duration(seconds: 3),
  otherSchedulers: Duration(seconds: 1),
  vanish: Duration(seconds: 2),
  ownFiles: Duration(seconds: 2),
  dataRelayCheck: Duration.zero,
  fileCheck: Duration.zero,
  fileCopy: Duration(seconds: 2),
  silentRelay: Duration.zero,
  silentRelays: Duration.zero,
  newRelays: Duration(milliseconds: 500),
);

/// How long a publish queue waits for a relay that says nothing.
const quickPublish = Duration(seconds: 2);

/// How long it waits before it tries again, in the tests of a relay that is
/// gone.
const quickRetry = Duration(milliseconds: 100);

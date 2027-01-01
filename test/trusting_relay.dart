import 'package:dostr_mock_relay/dostr_mock_relay.dart';

/// Has [relay] take a gift wrap only from who authenticates as one of
/// [trusted], as torii does in its public mode.
void takeWrapsFrom(MockRelay relay, Set<String> trusted) {
  relay
    ..requireAuthForEvents = true
    ..onMessage = (client, message) {
      if (message case ['EVENT', {'kind': 1059, 'id': final String id}]
          when client.authenticatedAs != null &&
              !trusted.contains(client.authenticatedAs)) {
        client.send(['OK', id, false, 'blocked: only people they trust']);
        return true;
      }
      return false;
    };
}

/// Those who authenticated on [relay].
Set<String> authenticatedOn(MockRelay relay) => {
  for (final [_, auth] in relay.received('AUTH'))
    (auth as Map)['pubkey'] as String,
};

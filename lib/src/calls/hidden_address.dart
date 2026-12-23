import 'package:flutter/foundation.dart';

import '../storage/local_store.dart';

/// Whether the calls of this device hide its IP address from the other.
class HiddenAddress extends ValueNotifier<bool> {
  static const _key = 'hides_address_in_calls';

  final LocalStore _store;

  HiddenAddress._(this._store, super.value);

  static Future<HiddenAddress> load(LocalStore store) async =>
      HiddenAddress._(store, await store.read(Tables.state, _key) != null);

  Future<void> set(bool isHidden) {
    value = isHidden;
    return isHidden
        ? _store.write(Tables.state, {_key: 'true'})
        : _store.delete(Tables.state, [_key]);
  }
}

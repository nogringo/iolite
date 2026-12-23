import 'package:flutter/foundation.dart';
import 'package:iolite/src/calls/hidden_address.dart';

/// Hides nothing until it is asked to, and saves nothing.
class FakeHiddenAddress extends ValueNotifier<bool> implements HiddenAddress {
  FakeHiddenAddress() : super(false);

  @override
  Future<void> set(bool isHidden) async => value = isHidden;
}

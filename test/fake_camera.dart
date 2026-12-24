import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';

/// Takes the place of the camera of the device.
class FakeCamera extends ImagePickerPlatform {
  /// The photo taken, or the problem, null when the user takes none.
  Object? answer;

  /// What it could not hand over while Android had no activity for iolite.
  XFile? lost;

  /// While there is one, the camera stays open.
  Completer<void>? open;

  @override
  Future<XFile?> getImageFromSource({
    required ImageSource source,
    ImagePickerOptions options = const ImagePickerOptions(),
  }) async {
    expect(source, ImageSource.camera);
    await open?.future;
    return switch (answer) {
      final Exception problem => throw problem,
      final photo => photo as XFile?,
    };
  }

  @override
  Future<LostDataResponse> getLostData() async {
    final photo = lost;
    lost = null;
    return photo == null
        ? LostDataResponse.empty()
        : LostDataResponse(
            file: photo,
            files: [photo],
            type: RetrieveType.image,
          );
  }
}

import 'package:material_ui/material_ui.dart';

/// What the user types in an [AddressField]: one address, or a pasted list.
class AddressController<T extends Object> extends TextEditingController {
  static final _separators = RegExp(r'[\s,]+');

  /// The address an input gives, null when it is not one.
  final T? Function(String input) parse;

  /// What the last [take] left in the field, since it is not an address.
  List<String> get refused => _refused;
  var _refused = const <String>[];

  AddressController(this.parse);

  bool get isBlank => text.trim().isEmpty;

  /// Moves the addresses out of the field.
  List<T> take() {
    final taken = <T>[];
    final refused = <String>[];
    for (final input in text.split(_separators)) {
      if (input.isEmpty) continue;
      final address = parse(input);
      address == null ? refused.add(input) : taken.add(address);
    }
    final rest = refused.join(' ');
    _refused = refused;
    value = TextEditingValue(
      text: rest,
      selection: TextSelection.collapsed(offset: rest.length),
    );
    return taken;
  }
}

/// Where the user gives the addresses to add to a list.
class AddressField extends StatelessWidget {
  final AddressController controller;
  final bool enabled;
  final bool autofocus;
  final String label;
  final String hint;

  /// Says that an input is not an address, and that several are not.
  final String Function(String input) refusedOne;
  final String Function(String inputs) refusedMany;

  /// The user is done typing: time to [AddressController.take].
  final VoidCallback onAdd;

  /// The text changed, and says nothing wrong anymore.
  final VoidCallback onChanged;

  const AddressField({
    super.key,
    required this.controller,
    required this.enabled,
    this.autofocus = false,
    required this.label,
    required this.hint,
    required this.refusedOne,
    required this.refusedMany,
    required this.onAdd,
    required this.onChanged,
  });

  void _onChanged(String text) {
    // a pasted list, or Enter where it breaks the line
    if (text.contains('\n')) {
      onAdd();
    } else {
      controller._refused = const [];
      onChanged();
    }
  }

  @override
  Widget build(BuildContext context) => TextField(
    controller: controller,
    enabled: enabled,
    autofocus: autofocus,
    // not one line, which would glue the lines of a pasted list
    minLines: 1,
    maxLines: 4,
    keyboardType: TextInputType.url,
    textInputAction: TextInputAction.done,
    autocorrect: false,
    enableSuggestions: false,
    onChanged: _onChanged,
    // in place of the default, which would leave the field
    onEditingComplete: onAdd,
    decoration: InputDecoration(
      labelText: label,
      hintText: hint,
      errorMaxLines: 3,
      errorText: switch (controller.refused) {
        [] => null,
        [final input] => refusedOne(input),
        final inputs => refusedMany(
          inputs.map((input) => '"$input"').join(', '),
        ),
      },
      suffixIcon: IconButton(
        tooltip: label,
        icon: const Icon(Icons.add),
        onPressed: enabled ? onAdd : null,
      ),
    ),
  );
}

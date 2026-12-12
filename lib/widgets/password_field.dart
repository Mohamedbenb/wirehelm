import 'package:flutter/material.dart';

/// An editable secret that starts masked and keeps keyboard suggestions off.
class PasswordField extends StatefulWidget {
  const PasswordField({
    super.key,
    required this.controller,
    required this.decoration,
    this.focusNode,
    this.enabled = true,
    this.maxLength,
    this.onSubmitted,
  });

  final TextEditingController controller;
  final InputDecoration decoration;
  final FocusNode? focusNode;
  final bool enabled;
  final int? maxLength;
  final ValueChanged<String>? onSubmitted;

  @override
  State<PasswordField> createState() => _PasswordFieldState();
}

class _PasswordFieldState extends State<PasswordField> {
  bool _visible = false;

  @override
  void didUpdateWidget(covariant PasswordField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled || oldWidget.controller != widget.controller) {
      _visible = false;
    }
  }

  @override
  Widget build(BuildContext context) => TextFormField(
    controller: widget.controller,
    focusNode: widget.focusNode,
    enabled: widget.enabled,
    obscureText: !_visible,
    autocorrect: false,
    enableSuggestions: false,
    enableIMEPersonalizedLearning: false,
    enableInteractiveSelection: false,
    keyboardType: TextInputType.visiblePassword,
    textInputAction: widget.onSubmitted == null ? null : TextInputAction.done,
    maxLength: widget.maxLength,
    onFieldSubmitted: widget.onSubmitted,
    decoration: widget.decoration.copyWith(
      suffixIcon: IconButton(
        tooltip: _visible ? 'Hide password' : 'Show password',
        icon: Icon(_visible ? Icons.visibility_off : Icons.visibility),
        onPressed: widget.enabled
            ? () => setState(() => _visible = !_visible)
            : null,
      ),
    ),
  );
}

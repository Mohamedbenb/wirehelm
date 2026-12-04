import 'package:flutter/material.dart';

/// A labeled group of related settings or navigation rows.
class ToolSection extends StatelessWidget {
  const ToolSection({super.key, required this.title, required this.children});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(4, 0, 4, 8),
          child: Semantics(
            header: true,
            child: Text(title, style: Theme.of(context).textTheme.titleMedium),
          ),
        ),
        Card(
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var index = 0; index < children.length; index++) ...[
                if (index > 0)
                  const Padding(
                    padding: EdgeInsetsDirectional.only(start: 56, end: 16),
                    child: Divider(height: 1),
                  ),
                children[index],
              ],
            ],
          ),
        ),
      ],
    ),
  );
}

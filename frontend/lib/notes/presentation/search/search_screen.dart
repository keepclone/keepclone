import 'package:flutter/material.dart';

/// The search page.
///
/// Deliberately a shell for now: the header opens it so the navigation is
/// real, but nothing searches yet. Search over note bodies has to happen on
/// the client -- the server never sees plaintext -- so it needs a local
/// index rather than a query parameter.
class SearchScreen extends StatelessWidget {
  const SearchScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const TextField(
          autofocus: true,
          decoration: InputDecoration(
            hintText: 'search',
            border: InputBorder.none,
          ),
        ),
      ),
      body: const Center(child: Text('Search is not built yet')),
    );
  }
}

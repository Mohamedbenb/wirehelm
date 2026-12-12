import 'package:flutter/material.dart';

import 'devices_screen.dart';
import 'local_customization_screen.dart';
import 'peripherals_screen.dart';

class WirehelmHome extends StatefulWidget {
  const WirehelmHome({super.key});

  @override
  State<WirehelmHome> createState() => _WirehelmHomeState();
}

class _WirehelmHomeState extends State<WirehelmHome> {
  final Set<int> _visited = {0};
  int _index = 0;

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: _index == 0,
    onPopInvokedWithResult: (popped, _) {
      if (!popped && _index != 0) setState(() => _index = 0);
    },
    child: Scaffold(
      body: IndexedStack(
        index: _index,
        children: [
          const LocalCustomizationScreen(),
          if (_visited.contains(1)) const DevicesScreen() else const SizedBox(),
          if (_visited.contains(2))
            const PeripheralsScreen()
          else
            const SizedBox(),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _index,
        onDestinationSelected: (index) => setState(() {
          _visited.add(index);
          _index = index;
        }),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.home_outlined),
            selectedIcon: Icon(Icons.home),
            label: 'Home',
          ),
          NavigationDestination(
            icon: Icon(Icons.devices_outlined),
            selectedIcon: Icon(Icons.devices),
            label: 'Devices',
          ),
          NavigationDestination(
            icon: Icon(Icons.headphones_outlined),
            selectedIcon: Icon(Icons.headphones),
            label: 'Peripherals',
          ),
        ],
      ),
    ),
  );
}

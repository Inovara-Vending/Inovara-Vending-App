import 'dart:typed_data';

import 'package:flutter/material.dart';

import 'machine/orange_protocol.dart';
import 'machine/serial_link.dart';

class ServicePage extends StatelessWidget {
  const ServicePage({super.key, required this.link});

  final SerialLink link;

  Future<void> _send(BuildContext context, Uint8List frame) async {
    if (!link.connected) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Connect the RS232 port first')),
      );
      return;
    }
    try {
      await link.send(frame);
    } on Exception catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error.toString())));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Machine service')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: <Widget>[
          OutlinedButton(
            onPressed: () => _connect(context),
            child: const Text('Connect port'),
          ),
          const SizedBox(height: 16),
          const Text('Queries'),
          Wrap(
            spacing: 8,
            children: <Widget>[
              _chip(context, 'Status', OrangeCommands.queryStatus()),
              _chip(context, 'Order', OrangeCommands.queryOrder()),
              _chip(context, 'Temperature', OrangeCommands.queryTemperature()),
              _chip(context, 'Position', OrangeCommands.queryPosition()),
              _chip(context, 'Oranges per cup', OrangeCommands.queryOrangesPerCup()),
              _chip(context, 'Warnings', OrangeCommands.queryWarnings()),
            ],
          ),
          const SizedBox(height: 16),
          const Text('Order'),
          Wrap(
            spacing: 8,
            children: <Widget>[
              _chip(context, 'Make 1 cup', OrangeCommands.order(1)),
              _chip(context, 'Make 2 cups', OrangeCommands.order(2)),
              _chip(context, 'Cancel', OrangeCommands.cancelOrder()),
              _chip(context, 'Stop now', OrangeCommands.stopNow()),
            ],
          ),
          const SizedBox(height: 16),
          const Text('Debug actuators. Each button turns that output on.'),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              for (final entry in debugActions.entries)
                _chip(context, entry.value, OrangeCommands.debug(entry.key, true)),
            ],
          ),
          const SizedBox(height: 8),
          OutlinedButton(
            onPressed: () => _send(context, OrangeCommands.debug(0x09, false)),
            child: const Text('Turn all debug sample off (initialize disable)'),
          ),
          const SizedBox(height: 16),
          const Text(
            'Parameter times use the factory unit of 10 ms. '
            'These buttons send the documented parameter ids with the values shown.',
          ),
          _param(context, 'Level mode, 8 oranges', 0x01, 0, 8, 0),
          _param(context, 'Count mode, 8 oranges', 0x01, 1, 8, 0),
          _param(context, 'Enable lid drop', 0x07, 1, 0, 0),
          _param(context, 'Enable pickup door', 0x08, 1, 0, 0),
        ],
      ),
    );
  }

  Future<void> _connect(BuildContext context) async {
    final ports = await link.listPorts();
    if (!context.mounted) {
      return;
    }
    final selected = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('RS232 port'),
        children: <Widget>[
          for (final port in (ports.isEmpty ? const <String>['/dev/ttyS1'] : ports))
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, port),
              child: Text(port),
            ),
        ],
      ),
    );
    if (selected == null) {
      return;
    }
    try {
      await link.open(selected);
      await link.send(OrangeCommands.queryStatus());
    } on Exception catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error.toString())));
      }
    }
  }

  Widget _chip(BuildContext context, String label, Uint8List frame) {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: OutlinedButton(
        onPressed: () => _send(context, frame),
        child: Text(label),
      ),
    );
  }

  Widget _param(BuildContext context, String label, int id, int a, int b, int c) {
    return Align(
      alignment: Alignment.centerLeft,
      child: TextButton(
        onPressed: () => _send(context, OrangeCommands.setParameter(id, a, b, c)),
        child: Text(label),
      ),
    );
  }
}

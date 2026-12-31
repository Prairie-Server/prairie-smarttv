// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../theme/prairie_theme.dart';
import '../watch_party/watch_party_models.dart';

/// Asks for a party code with an on-screen pad, so no TV keyboard is needed.
/// [onJoin] returns null when it worked, or the reason to show.
Future<void> showPartyCodeDialog(BuildContext context, {required Future<String?> Function(String code) onJoin}) =>
    showDialog<void>(
      context: context,
      builder: (context) => PartyCodeDialog(onJoin: onJoin),
    );

class PartyCodeDialog extends StatefulWidget {
  const PartyCodeDialog({super.key, required this.onJoin});

  final Future<String?> Function(String code) onJoin;

  @override
  State<PartyCodeDialog> createState() => _PartyCodeDialogState();
}

class _PartyCodeDialogState extends State<PartyCodeDialog> {
  final _joinFocus = FocusNode();
  String _code = '';
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _joinFocus.dispose();
    super.dispose();
  }

  void _type(String character) {
    if (_busy || _code.length >= partyCodeLength) return;
    setState(() {
      _code += character;
      _error = null;
    });
    // The full code only needs OK once more.
    if (_code.length == partyCodeLength) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _joinFocus.requestFocus();
      });
    }
  }

  void _delete() {
    if (_busy || _code.isEmpty) return;
    setState(() {
      _code = _code.substring(0, _code.length - 1);
      _error = null;
    });
  }

  Future<void> _join() async {
    if (_busy || _code.length != partyCodeLength) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final error = await widget.onJoin(_code);
    if (!mounted) return;
    if (error == null) {
      // The party may already be playing and have closed this dialog.
      if (ModalRoute.of(context)?.isCurrent ?? false) Navigator.pop(context);
      return;
    }
    setState(() {
      _busy = false;
      _error = error;
    });
  }

  @override
  Widget build(BuildContext context) {
    final complete = _code.length == partyCodeLength;
    return PopScope(
      canPop: !_busy,
      child: AlertDialog(
        backgroundColor: PrairieColors.bgElevated,
        title: const Text(
          'Join a party',
          style: TextStyle(fontFamily: 'Fraunces', color: PrairieColors.ink),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('Enter the 8-character code from the host.', style: TextStyle(color: PrairieColors.muted)),
            const SizedBox(height: 16),
            Semantics(
              label: _code.isEmpty ? 'No code entered' : 'Code ${_code.split('').join(' ')}',
              excludeSemantics: true,
              child: Text(
                formatPartyCode(_code.padRight(partyCodeLength, '·')),
                style: const TextStyle(
                  color: PrairieColors.ink,
                  fontSize: 30,
                  letterSpacing: 6,
                  fontFamily: 'monospace',
                ),
              ),
            ),
            SizedBox(
              height: 32,
              child: _error == null
                  ? null
                  : Center(
                      child: Text(_error!, style: const TextStyle(color: PrairieColors.danger)),
                    ),
            ),
            for (var row = 0; row < partyCodeAlphabet.length; row += 8)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final character in partyCodeAlphabet.substring(row, row + 8).split(''))
                    _KeypadButton(
                      character: character,
                      autofocus: character == partyCodeAlphabet[0],
                      onPressed: () => _type(character),
                    ),
                ],
              ),
          ],
        ),
        actions: [
          TextButton.icon(
            onPressed: _code.isEmpty || _busy ? null : _delete,
            icon: const Icon(Icons.backspace_outlined),
            label: const Text('Delete'),
          ),
          TextButton.icon(
            onPressed: _busy ? null : () => Navigator.pop(context),
            icon: const Icon(Icons.close),
            label: const Text('Cancel'),
          ),
          ElevatedButton.icon(
            focusNode: _joinFocus,
            onPressed: complete && !_busy ? _join : null,
            icon: const Icon(Icons.login),
            label: Text(_busy ? 'Joining…' : 'Join party'),
          ),
        ],
      ),
    );
  }
}

/// One character of the on-screen code keypad.
class _KeypadButton extends StatelessWidget {
  const _KeypadButton({required this.character, required this.autofocus, required this.onPressed});

  final String character;
  final bool autofocus;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(4),
    child: SizedBox(
      width: 48,
      height: 44,
      child: TextButton(
        autofocus: autofocus,
        style: TextButton.styleFrom(padding: EdgeInsets.zero, foregroundColor: PrairieColors.ink),
        onPressed: onPressed,
        child: Text(character, style: const TextStyle(fontSize: 20)),
      ),
    ),
  );
}

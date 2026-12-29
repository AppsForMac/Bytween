import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../core/journal.dart';
import '../core/models.dart';
import '../core/receiver.dart';

// Ordinary files keep encrypted transfer, resume and older peers working.
// No user text goes in the filename, notification, or transfer metadata.
const maxTextBytes = 64 * 1024;
const _limitMessage = 'Text must fit in 64 KiB. Send a file for longer text.';
final _name = RegExp(r'^Clipboard-[A-Za-z0-9_-]{10}\.txt$');

String? _problem(String text) {
  if (text.isEmpty) return 'Type or paste some text first.';
  if (text.length > maxTextBytes || utf8.encode(text).length > maxTextBytes) {
    return _limitMessage;
  }
  if (text.contains('\u0000')) return 'Only plain text can be shared.';
  return null;
}

Future<String> stageClipboardText(Journal journal, String text) async {
  final problem = _problem(text);
  if (problem != null) throw TransferException(problem);
  final dir = Directory(p.join(journal.imports.path, secret()));
  await dir.create(recursive: true);
  try {
    final name = 'Clipboard-${secret().substring(0, 10)}.txt';
    final file = File(p.join(dir.path, name));
    await file.writeAsBytes(utf8.encode(text), flush: true);
    return file.path;
  } catch (_) {
    await dir.delete(recursive: true);
    rethrow;
  }
}

bool _isText(Entry e) =>
    !e.directory &&
    e.size > 0 &&
    e.size <= maxTextBytes &&
    _name.hasMatch(e.path);
bool hasClipboardText(Job job) =>
    job.incoming && job.state == JobState.complete && job.entries.any(_isText);

Future<String> readClipboardText(Journal journal, Job job, Entry entry) async {
  const invalid = TransferException(
    'The received text is missing or has changed.',
  );
  if (!hasClipboardText(job) ||
      !job.entries.contains(entry) ||
      !_isText(entry)) {
    throw invalid;
  }
  final folder = journal.destination(job);
  final file = File(p.join(folder.path, entry.path));
  if (await FileSystemEntity.type(folder.path, followLinks: false) !=
          FileSystemEntityType.directory ||
      await FileSystemEntity.type(file.path, followLinks: false) !=
          FileSystemEntityType.file) {
    throw invalid;
  }
  final input = await file.open();
  try {
    if (await input.length() != entry.size) throw invalid;
    final bytes = await input.read(entry.size);
    if (bytes.length != entry.size) throw invalid;
    // A leading U+FEFF can be part of pasted text. Preserve it verbatim.
    final text = utf8.decode([0, ...bytes]).substring(1);
    if (_problem(text) != null) throw invalid;
    return text;
  } on FormatException {
    throw invalid;
  } finally {
    await input.close();
  }
}

Future<String?> composeClipboardText(
  BuildContext context, {
  String initial = '',
  bool paste = false,
}) => showDialog<String>(
  context: context,
  builder: (_) => _Composer(initial, paste),
);

class _Composer extends StatefulWidget {
  const _Composer(this.initial, this.pasteOnOpen);
  final bool pasteOnOpen;
  final String initial;
  @override
  State<_Composer> createState() => _ComposerState();
}

class _ComposerState extends State<_Composer> {
  late final controller = TextEditingController(text: widget.initial);
  String? error;

  @override
  void initState() {
    super.initState();
    // Only the explicit Paste text action opts in. Shared text never does.
    if (widget.pasteOnOpen && widget.initial.isEmpty) paste();
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  Future<void> paste() async {
    final before = controller.value;
    try {
      final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
      if (!mounted || controller.text != before.text) return;
      if (text == null || text.isEmpty) {
        setState(() => error = 'No plain text on the clipboard.');
        return;
      }
      final selection = before.selection;
      final start = selection.isValid ? selection.start : before.text.length;
      final end = selection.isValid ? selection.end : start;
      final result = before.text.replaceRange(start, end, text);
      final problem = _problem(result);
      setState(() => error = problem);
      if (problem == null) {
        controller.value = TextEditingValue(
          text: result,
          selection: TextSelection.collapsed(offset: start + text.length),
        );
      }
    } on PlatformException {
      if (mounted) {
        setState(
          () => error =
              'Cannot access the clipboard. Try pasting into the field.',
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: const Text('Review text'),
    content: SizedBox(
      width: 420,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text(
            'Edit or type below. Add the .txt file to your transfer, then choose a device and send. Nothing is sent automatically.',
          ),
          const SizedBox(height: 12),
          TextField(
            controller: controller,
            autofocus: true,
            minLines: 3,
            maxLines: 7,
            autocorrect: false,
            enableSuggestions: false,
            onChanged: (_) {
              if (error != null) setState(() => error = null);
            },
            decoration: InputDecoration(
              hintText: 'Type or paste text',
              errorText: error,
              errorMaxLines: 3,
              border: const OutlineInputBorder(),
            ),
          ),
          TextButton.icon(
            onPressed: paste,
            icon: const Icon(Icons.content_paste),
            label: const Text('Paste from clipboard'),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: () {
          final problem = _problem(controller.text);
          if (problem != null) {
            setState(() => error = problem);
            return;
          }
          Navigator.pop(context, controller.text);
        },
        child: const Text('Add to transfer'),
      ),
    ],
  );
}

Future<void> previewClipboardText(
  BuildContext context,
  Journal journal,
  Job job,
) async {
  if (!hasClipboardText(job)) return;
  final entries = job.entries.where(_isText).toList();
  final entry = entries.length == 1
      ? entries.single
      : await showDialog<Entry>(
          context: context,
          builder: (context) => SimpleDialog(
            title: const Text('Choose text'),
            children: [
              for (final e in entries)
                SimpleDialogOption(
                  onPressed: () => Navigator.pop(context, e),
                  child: Text(e.path),
                ),
            ],
          ),
        );
  if (entry == null || !context.mounted) return;
  final text = await readClipboardText(journal, job, entry);
  if (!context.mounted) return;
  await confirmClipboardCopy(context, job.peer.name, text);
}

Future<void> confirmClipboardCopy(
  BuildContext context,
  String sender,
  String text,
) async {
  final copy = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      scrollable: true,
      title: Text('Text from $sender'),
      content: SizedBox(width: 420, child: SelectableText(text)),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: const Text('Copy to clipboard'),
        ),
      ],
    ),
  );
  if (copy != true) return;
  await Clipboard.setData(ClipboardData(text: text));
  if (context.mounted) {
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('Text copied')));
  }
}

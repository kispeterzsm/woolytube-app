part of '../playlist_detail_page.dart';

typedef _TrackRenameResult = ({String title, String fileName});

/// Edits a track's shown title and its file name. Owns its text
/// controllers, so they are disposed only after the dialog is gone.
class _TrackRenameDialog extends StatefulWidget {
  const _TrackRenameDialog({
    required this.title,
    required this.fileName,
    required this.hasFile,
  });

  final String title;

  /// The editable part of the file name (no number prefix or extension).
  final String fileName;
  final bool hasFile;

  @override
  State<_TrackRenameDialog> createState() => _TrackRenameDialogState();
}

class _TrackRenameDialogState extends State<_TrackRenameDialog> {
  late final TextEditingController _title = TextEditingController(
    text: widget.title,
  );
  late final TextEditingController _fileName = TextEditingController(
    text: widget.hasFile ? widget.fileName : '',
  );

  @override
  void dispose() {
    _title.dispose();
    _fileName.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: const Color(0xFF2A2A2A),
      title: const Text(
        'Edit title & file name',
        style: TextStyle(color: Colors.white),
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TapToPlaceCursorTextField(
            key: const ValueKey('track-rename-title'),
            controller: _title,
            style: const TextStyle(color: Colors.white),
            decoration: InputDecoration(
              labelText: 'Title',
              labelStyle: const TextStyle(color: _muted),
              hintText: widget.title,
              hintStyle: const TextStyle(color: Color(0xFF555555)),
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          TapToPlaceCursorTextField(
            key: const ValueKey('track-rename-file'),
            controller: _fileName,
            enabled: widget.hasFile,
            style: const TextStyle(color: Colors.white),
            decoration: InputDecoration(
              labelText: 'File name',
              labelStyle: const TextStyle(color: _muted),
              hintText: widget.hasFile ? widget.fileName : 'No file on disk',
              hintStyle: const TextStyle(color: Color(0xFF555555)),
              helperText:
                  widget.hasFile
                      ? 'The number in front and the extension stay the same'
                      : null,
              helperMaxLines: 2,
              helperStyle: const TextStyle(color: Color(0xFF666666)),
              border: const OutlineInputBorder(),
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel', style: TextStyle(color: _muted)),
        ),
        TextButton(
          onPressed:
              () => Navigator.pop<_TrackRenameResult>(context, (
                title: _title.text,
                fileName: _fileName.text,
              )),
          child: const Text('Save', style: TextStyle(color: Color(0xFF4A9EFF))),
        ),
      ],
    );
  }
}

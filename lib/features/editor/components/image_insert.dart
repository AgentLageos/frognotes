import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';

import 'package:frognotes/core/providers/global_providers.dart';
import 'package:frognotes/features/editor/models/page/image_model.dart';
import 'package:frognotes/l10n/app_localizations.dart';

/// The image inserted last, until the page showing it has selected it (it is selected right
/// after inserting, to move or resize it).
typedef InsertedImage = ({int docID, int pageID, ImageModel image});

final insertedImageProvider = NotifierProvider<InsertedImageNotifier, InsertedImage?>(InsertedImageNotifier.new);

class InsertedImageNotifier extends Notifier<InsertedImage?> {
  @override
  InsertedImage? build() => null;

  void set(InsertedImage? value) => state = value;
}

/// An image picked to insert: its encoded bytes and its height / width.
typedef PickedImage = ({Uint8List bytes, double aspect});

final ImagePicker _picker = ImagePicker();

/// Asks for the source (gallery or camera) and the image; null when cancelled.
Future<PickedImage?> pickImage(BuildContext context) async {
  final text = AppLocalizations.of(context)!;
  final source = await showModalBottomSheet<ImageSource>(
    context: context,
    builder: (context) => SafeArea(
      child: Wrap(
        children: [
          ListTile(
            leading: const Icon(Icons.photo_library),
            title: Text(text.gallery),
            onTap: () => Navigator.pop(context, ImageSource.gallery),
          ),
          ListTile(
            leading: const Icon(Icons.camera_alt),
            title: Text(text.camera),
            onTap: () => Navigator.pop(context, ImageSource.camera),
          ),
        ],
      ),
    ),
  );
  if (source == null) return null;
  final file = await _picker.pickImage(source: source);
  if (file == null) return null;
  final bytes = await file.readAsBytes();

  // Only the size is read here (no decoded picture is kept, see DecodedImages).
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  final descriptor = await ui.ImageDescriptor.encoded(buffer);
  final aspect = descriptor.height / descriptor.width;
  descriptor.dispose();
  buffer.dispose();
  return (bytes: bytes, aspect: aspect);
}

/// Inserts [image] into page [pageID] of document [docID]: centred on [center] (page position,
/// mm) at up to half the page's width and height, kept on the page; without [center] 80 % of the
/// page wide at its top left. Does nothing when the page isn't loaded (any more). The page then
/// selects the image (see [insertedImageProvider]).
Future<void> insertImage(WidgetRef ref, int docID, int pageID, PickedImage image, {Offset? center}) async {
  final page = ref.read(documentProvider(docID)).loadedPage(pageID);
  if (page == null) {
    debugPrint('insertImage: page $pageID is not loaded, image not inserted');
    return;
  }
  final double width;
  final Offset position;
  if (center == null) {
    width = page.pageWidth * 0.8;
    position = Offset(page.pageWidth * 0.1, page.pageHeight * 0.1);
  } else {
    width = (page.pageWidth / 2).clamp(0, page.pageHeight / 2 / image.aspect).toDouble();
    final height = width * image.aspect;
    double place(double at, double length, double room) => (at - length / 2).clamp(0, room - length).toDouble();
    position = Offset(place(center.dx, width, page.pageWidth), place(center.dy, height, page.pageHeight));
  }
  final model = ImageModel(height: image.aspect * width, width: width, position: position, rotation: 0, encodedBytes: image.bytes);
  await ref.read(documentProvider(docID).notifier).modifyElements(pageID, [], [model], [], []);
  ref.read(insertedImageProvider.notifier).set((docID: docID, pageID: pageID, image: model));
}

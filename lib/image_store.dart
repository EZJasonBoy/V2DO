import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_widget_from_html_core/flutter_widget_from_html_core.dart';

import 'avatar.dart';
import 'forum.dart';
import 'reader_store.dart';

class ImageStore {
  static final instance = ImageStore();
  final _pending = <String, Future<Uint8List>>{};
  final _sizes = <String, int>{};
  final int budget;
  int bytes = 0;
  int _version = 0;
  Directory? _root;
  ImageStore({this.budget = 64 * 1024 * 1024});

  static String scope() =>
      '${readerScope(forums.first)}|${readerScope(forums.last)}';
  Future<void> init(Directory dir) async {
    try {
      await dir.create(recursive: true);
      final found = <(String, int, DateTime)>[];
      await for (final f in dir.list(followLinks: false)) {
        if (f is! File) continue;
        final name = f.uri.pathSegments.last;
        if (!RegExp(r'^[a-f0-9]{64}(\.tmp)?$').hasMatch(name)) continue;
        final stat = await f.stat();
        if (name.endsWith('.tmp') ||
            DateTime.now().difference(stat.modified).inDays >= 5) {
          await f.delete();
          continue;
        }
        found.add((name, stat.size, stat.modified));
      }
      found.sort((a, b) => a.$3.compareTo(b.$3));
      for (final item in found) {
        _sizes[item.$1] = item.$2;
        bytes += item.$2;
      }
      _root = dir;
      await _trim();
    } on FileSystemException {
      /* A cache failure must not prevent online reading. */
    }
  }

  Future<void> _trim() async {
    while (bytes > budget && _sizes.isNotEmpty) {
      final first = _sizes.keys.first;
      bytes -= _sizes.remove(first)!;
      try {
        await File('${_root!.path}/$first').delete();
      } on FileSystemException {}
    }
  }

  Future<void> clear() async {
    _version++;
    _pending.clear();
    final names = _sizes.keys.toList();
    _sizes.clear();
    bytes = 0;
    for (final name in names) {
      try {
        await File('${_root!.path}/$name').delete();
      } on FileSystemException {}
    }
  }

  Future<Uint8List> load(String key, Future<Uint8List> Function() fetch) {
    final name = sha256.convert(utf8.encode(key)).toString();
    final version = _version;
    return _pending.putIfAbsent(
      name,
      () => _read(name, version, fetch).whenComplete(() {
        if (version == _version) _pending.remove(name);
      }),
    );
  }

  Future<Uint8List> _read(
    String name,
    int version,
    Future<Uint8List> Function() fetch,
  ) async {
    final root = _root;
    if (root == null) return fetch();
    final file = File('${root.path}/$name');
    final size = _sizes[name];
    if (size != null) {
      try {
        final data = await file.readAsBytes();
        if (data.length == size && data.isNotEmpty && version == _version) {
          _sizes.remove(name);
          _sizes[name] = size;
          return data;
        }
      } on FileSystemException {}
      bytes -= _sizes.remove(name) ?? 0;
    }
    final data = await fetch();
    if (data.isEmpty || data.length > budget ~/ 4 || version != _version)
      return data;
    try {
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsBytes(data);
      if (version != _version) {
        await tmp.delete();
        return data;
      }
      await tmp.rename(file.path);
      if (version != _version) {
        await file.delete();
        return data;
      }
      _sizes[name] = data.length;
      bytes += data.length;
      await _trim();
    } on FileSystemException {}
    return data;
  }
}

class ReaderWidgetFactory extends WidgetFactory {
  @override
  ImageProvider? imageProviderFromNetwork(String url) =>
      url.startsWith('https://')
      ? _ReaderImage(url, ImageStore.scope())
      : super.imageProviderFromNetwork(url);
}

class _ReaderImage extends ImageProvider<_ReaderImage> {
  final String url, scope;
  const _ReaderImage(this.url, this.scope);
  @override
  Future<_ReaderImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);
  @override
  ImageStreamCompleter loadImage(
    _ReaderImage key,
    ImageDecoderCallback decode,
  ) => MultiFrameImageStreamCompleter(scale: 1, codec: _decode(decode));
  Future<ui.Codec> _decode(ImageDecoderCallback decode) async {
    final data = await AvatarLoader.image(url);
    return decode(await ui.ImmutableBuffer.fromUint8List(data));
  }

  @override
  int get hashCode => Object.hash(url, scope);
  @override
  bool operator ==(Object other) =>
      other is _ReaderImage && other.url == url && other.scope == scope;
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

/// 虎牙 WUP/Tars over HTTP 客户端（cdnws.api.huya.com）
///
/// 协议结构已用真实抓包逐字节校验：
///   baseinfo = Tars{0:int64 uid, 1:str guid, 2:str ua, 3:str "HUYA&ZH&2052",
///                  4:str "", 5:str "", 6:zero, 7:str "", 8:str4 cookie(带空格),
///                  9:str traceId, 10:map{}}
///   body     = Tars{1:int2 3, 2:int1 0, 3:int4 msgType, 4:int4 reqId,
///                  5:str servant, 6:str func, 7:bytes sBuffer, 10:map{}}
///   sBuffer  = Tars{0:str "tReq", 1:struct{0:int64 uid, 1:str guid,
///                                          2:str ua, 4:str4 cookie(无空格)}}
class HuyaWupResult {
  HuyaWupResult({
    required this.ok,
    required this.strings,
    required this.ints,
    this.error = '',
    this.byteLength = 0,
  });
  final bool ok;
  final List<String> strings;
  final List<int> ints;
  final String error;
  final int byteLength;
}

// ─────────────────────────── Tars 写入 ───────────────────────────
class _TarsW {
  final BytesBuilder _b = BytesBuilder();
  Uint8List take() => _b.toBytes();

  void _head(int tag, int type) {
    if (tag < 15) {
      _b.addByte((tag << 4) | type);
    } else {
      _b.addByte(0xF0 | type);
      _b.addByte(tag);
    }
  }

  void _raw(Uint8List v) => _b.add(v);

  Uint8List _be(int bytes, int value) {
    final d = ByteData(bytes);
    switch (bytes) {
      case 1:
        d.setInt8(0, value);
        break;
      case 2:
        d.setInt16(0, value, Endian.big);
        break;
      case 4:
        d.setInt32(0, value, Endian.big);
        break;
      case 8:
        d.setInt64(0, value, Endian.big);
        break;
    }
    return d.buffer.asUint8List();
  }

  /// 长度/整数通用写法（tag 0）
  void _anyInt(int v) {
    if (v == 0) {
      _head(0, 12);
    } else if (v >= -128 && v <= 127) {
      _head(0, 0);
      _raw(_be(1, v));
    } else if (v >= -32768 && v <= 32767) {
      _head(0, 1);
      _raw(_be(2, v));
    } else {
      _head(0, 2);
      _raw(_be(4, v));
    }
  }

  void int8(int tag, int v) {
    _head(tag, 3);
    _raw(_be(8, v));
  }

  void int4(int tag, int v) {
    if (v == 0) {
      _head(tag, 12);
    } else if (v >= -128 && v <= 127) {
      _head(tag, 0);
      _raw(_be(1, v));
    } else if (v >= -32768 && v <= 32767) {
      _head(tag, 1);
      _raw(_be(2, v));
    } else {
      _head(tag, 2);
      _raw(_be(4, v));
    }
  }

  void int2(int tag, int v) => int4(tag, v);
  void int1(int tag, int v) => int4(tag, v);
  void zero(int tag) => _head(tag, 12);

  void str(int tag, String s) {
    final b = utf8.encode(s);
    if (b.length <= 255) {
      _head(tag, 6);
      _b.addByte(b.length);
    } else {
      _head(tag, 7);
      _raw(_be(4, b.length));
    }
    _raw(Uint8List.fromList(b));
  }

  void bytes(int tag, Uint8List payload) {
    _head(tag, 13);
    _head(0, 0); // element type = byte
    _anyInt(payload.length);
    _raw(payload);
  }

  void emptyMap(int tag) {
    _head(tag, 8);
    _head(0, 12); // length = 0
  }

  void structBegin(int tag) => _head(tag, 10);
  void structEnd() => _head(0, 11);
}

// ─────────────────────────── Tars 读取 ───────────────────────────
class _TarsR {
  _TarsR(this.b) : i = 0;
  final Uint8List b;
  int i;

  final List<String> strings = [];
  final List<int> ints = [];

  bool get done => i >= b.length;

  int _u8() => b[i++];
  int _int(int n) {
    final d = ByteData.sublistView(b, i, i + n);
    i += n;
    switch (n) {
      case 1:
        return d.getInt8(0);
      case 2:
        return d.getInt16(0, Endian.big);
      case 4:
        return d.getInt32(0, Endian.big);
      default:
        return d.getInt64(0, Endian.big);
    }
  }

  (int, int) _head() {
    final c = _u8();
    var tag = (c >> 4) & 0xF;
    final ty = c & 0xF;
    if (tag == 15) tag = _u8();
    return (tag, ty);
  }

  int _peekType() => b[i] & 0xF;

  int _len() {
    final (_, ty) = _head();
    switch (ty) {
      case 12:
        return 0;
      case 0:
        return _int(1);
      case 1:
        return _int(2);
      case 2:
        return _int(4);
      case 3:
        return _int(8);
      default:
        throw const FormatException('bad length type');
    }
  }

  void _value(int ty, int depth) {
    if (depth > 24) throw const FormatException('too deep');
    switch (ty) {
      case 12:
      case 14:
      case 15:
        return;
      case 0:
        ints.add(_int(1));
        return;
      case 1:
        ints.add(_int(2));
        return;
      case 2:
        ints.add(_int(4));
        return;
      case 3:
        ints.add(_int(8));
        return;
      case 4:
        i += 4;
        return;
      case 5:
        i += 8;
        return;
      case 6:
        final n = _u8();
        _str(n);
        return;
      case 7:
        final n = _int(4);
        if (n < 0 || n > 4 * 1024 * 1024) throw const FormatException('bad str4');
        _str(n);
        return;
      case 13:
        _head(); // element type head
        final n = _len();
        if (n < 0 || i + n > b.length) throw const FormatException('bad bytes');
        final inner = Uint8List.sublistView(b, i, i + n);
        i += n;
        // sBuffer 内层继续递归解析
        try {
          final r = _TarsR(inner);
          r.walk();
          strings.addAll(r.strings);
          ints.addAll(r.ints);
        } catch (_) {}
        return;
      case 8:
        final n = _len();
        for (var k = 0; k < n; k++) {
          final (_, kt) = _head();
          _value(kt, depth + 1);
          final (_, vt) = _head();
          _value(vt, depth + 1);
        }
        return;
      case 9:
        final n = _len();
        for (var k = 0; k < n; k++) {
          final (_, vt) = _head();
          _value(vt, depth + 1);
        }
        return;
      case 10:
        while (!done) {
          if (_peekType() == 11) {
            _head();
            break;
          }
          final (_, vt) = _head();
          _value(vt, depth + 1);
        }
        return;
      default:
        throw FormatException('unknown type $ty');
    }
  }

  void _str(int n) {
    if (n < 0 || i + n > b.length) throw const FormatException('bad str');
    final s = utf8.decode(Uint8List.sublistView(b, i, i + n), allowMalformed: true);
    i += n;
    if (s.isNotEmpty) strings.add(s);
  }

  void walk() {
    while (!done) {
      final (_, ty) = _head();
      _value(ty, 0);
    }
  }
}

/// 结构化解析失败时的兜底：扫描所有「str1 头 + 可打印 UTF-8」片段
List<String> _harvestStrings(Uint8List b) {
  final out = <String>[];
  for (var p = 0; p + 2 < b.length; p++) {
    final c = b[p];
    if ((c & 0x0F) != 6) continue;
    final n = b[p + 1];
    if (n < 3 || n > 200 || p + 2 + n > b.length) continue;
    final seg = Uint8List.sublistView(b, p + 2, p + 2 + n);
    var ok = true;
    for (final x in seg) {
      if (x < 0x20 && x != 0x09) {
        ok = false;
        break;
      }
    }
    if (!ok) continue;
    final s = utf8.decode(seg, allowMalformed: true);
    if (s.length == n && !s.contains('\uFFFD')) out.add(s);
  }
  return out;
}

class HuyaWup {
  static int _reqId = 1;
  static final Random _rnd = Random();

  static String _hex(int n) {
    const cs = '0123456789abcdef';
    return List.generate(n, (_) => cs[_rnd.nextInt(16)]).join();
  }

  static String guidFrom(String cookie) {
    final m = RegExp(r'(?:^|;\s*)guid=([0-9a-fA-F]{32})').firstMatch(cookie);
    return m?.group(1) ?? _hex(32);
  }

  static int uidFrom(String cookie) {
    for (final k in const ['udb_uid', 'yyuid', 'uid']) {
      final m = RegExp('(?:^|;\\s*)$k=([0-9]+)').firstMatch(cookie);
      if (m != null) {
        final v = int.tryParse(m.group(1)!) ?? 0;
        if (v > 0) return v;
      }
    }
    return 0;
  }

  static Uint8List _baseInfo({
    required int uid,
    required String guid,
    required String ua,
    required String cookie,
    required String traceId,
  }) {
    final w = _TarsW();
    w.int8(0, uid);
    w.str(1, guid);
    w.str(2, ua);
    w.str(3, 'HUYA&ZH&2052');
    w.str(4, '');
    w.str(5, '');
    w.zero(6);
    w.str(7, '');
    w.str(8, cookie.replaceAll(';', '; '));
    w.str(9, traceId);
    w.emptyMap(10);
    return w.take();
  }

  static Uint8List _body({
    required String servant,
    required String func,
    required String reqName,
    required int uid,
    required String guid,
    required String ua,
    required String cookie,
  }) {
    final inner = _TarsW();
    inner.int8(0, uid);
    inner.str(1, guid);
    inner.str(2, ua);
    inner.str(4, cookie.replaceAll('; ', ';'));
    inner.structEnd();

    final buf = _TarsW();
    buf.structBegin(0);
    buf.str(0, reqName);
    buf.structBegin(1);
    buf._raw(inner.take());
    buf.structEnd();

    final w = _TarsW();
    w.int2(1, 3);
    w.int1(2, 0);
    w.int4(3, 0);
    w.int4(4, _reqId++);
    w.str(5, servant);
    w.str(6, func);
    w.bytes(7, buf.take());
    w.int4(8, 0);
    w.emptyMap(9);
    w.emptyMap(10);
    return w.take();
  }

  static Future<HuyaWupResult> call({
    required String servant,
    required String func,
    required String cookie,
    String reqName = 'tReq',
    String ua = 'webh5&0.1.0&websocket',
    String origin = 'https://i.huya.com',
    String referer = 'https://i.huya.com/',
  }) async {
    final uid = uidFrom(cookie);
    if (uid <= 0) {
      return HuyaWupResult(ok: false, strings: const [], ints: const [], error: 'Cookie 里没有 uid');
    }
    final guid = guidFrom(cookie);
    final traceId = '${_hex(16)}:${_hex(16)}:0:0';
    final bi = base64.encode(_baseInfo(
      uid: uid, guid: guid, ua: ua, cookie: cookie, traceId: traceId,
    ));
    final body = _body(
      servant: servant, func: func, reqName: reqName,
      uid: uid, guid: guid, ua: ua, cookie: cookie,
    );
    final ts = DateTime.now().millisecondsSinceEpoch;
    final url = 'https://cdnws.api.huya.com/?baseinfo=${Uri.encodeQueryComponent(bi)}&timestamp=$ts';

    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      final req = await client.postUrl(Uri.parse(url)).timeout(const Duration(seconds: 9));
      req.headers.set('User-Agent',
          'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Safari/537.36');
      req.headers.set('Accept', '*/*');
      req.headers.set('Accept-Language', 'zh-CN,zh;q=0.9');
      req.headers.set('Origin', origin);
      req.headers.set('Referer', referer);
      req.contentLength = body.length;
      req.add(body);
      final resp = await req.close().timeout(const Duration(seconds: 10));
      if (resp.statusCode != 200) {
        return HuyaWupResult(
            ok: false, strings: const [], ints: const [], error: 'HTTP ${resp.statusCode}');
      }
      final chunks = <int>[];
      await for (final c in resp.timeout(const Duration(seconds: 12))) {
        chunks.addAll(c);
        if (chunks.length > 2 * 1024 * 1024) break;
      }
      final bytes = Uint8List.fromList(chunks);
      if (bytes.isEmpty) {
        return HuyaWupResult(ok: false, strings: const [], ints: const [], error: '空响应');
      }

      final r = _TarsR(bytes);
      try {
        r.walk();
      } catch (_) {}
      var strings = r.strings;
      if (strings.length < 2) {
        final harvested = _harvestStrings(bytes);
        if (harvested.length > strings.length) strings = harvested;
      }
      return HuyaWupResult(
        ok: strings.isNotEmpty,
        strings: strings,
        ints: r.ints,
        byteLength: bytes.length,
        error: strings.isEmpty ? '响应里没解析到字符串' : '',
      );
    } catch (e) {
      return HuyaWupResult(ok: false, strings: const [], ints: const [], error: '$e');
    } finally {
      client.close(force: true);
    }
  }
}

class HuyaBaseInfo {
  HuyaBaseInfo({this.nick = '', this.avatar = '', this.hyId = '', this.diag = ''});
  final String nick;
  final String avatar;
  final String hyId;
  final String diag;
  bool get useful => nick.isNotEmpty || avatar.isNotEmpty;
}

class HuyaProfileApi {
  static const Set<String> _skip = {
    'webLiveUI', 'getWebUserBaseInfo', 'tReq', 'tRsp', 'wupu',
    'getUserLevelPrivilegePage', 'HUYA', 'ZH', '2052',
  };

  /// webLiveUI.getWebUserBaseInfo → 真实昵称 / 头像 / 虎牙号
  static Future<HuyaBaseInfo> baseInfo(String cookie) async {
    final r = await HuyaWup.call(
      servant: 'webLiveUI',
      func: 'getWebUserBaseInfo',
      cookie: cookie,
      ua: 'webh5&0.1.0&websocket',
      origin: 'https://i.huya.com',
      referer: 'https://i.huya.com/',
    );
    if (!r.ok) return HuyaBaseInfo(diag: '✗ getWebUserBaseInfo — ${r.error}');

    String avatar = '';
    String hyId = '';
    String nick = '';
    for (final s in r.strings) {
      if (avatar.isEmpty && s.startsWith('http') && s.contains('/avatar/')) {
        avatar = s;
        continue;
      }
      if (hyId.isEmpty && RegExp(r'^hy_\d+$').hasMatch(s)) {
        hyId = s;
        continue;
      }
      if (nick.isEmpty &&
          !_skip.contains(s) &&
          !s.startsWith('http') &&
          !s.contains('=') &&
          !s.contains(';') &&
          !RegExp(r'^[0-9a-fA-F:]{16,}$').hasMatch(s) &&
          !RegExp(r'^\d+$').hasMatch(s) &&
          s.length <= 32) {
        nick = s;
      }
    }
    final hits = <String>[
      if (nick.isNotEmpty) '昵称',
      if (avatar.isNotEmpty) '头像',
      if (hyId.isNotEmpty) '虎牙号',
    ];
    return HuyaBaseInfo(
      nick: nick,
      avatar: avatar,
      hyId: hyId,
      diag: hits.isEmpty
          ? '· getWebUserBaseInfo — ${r.byteLength} 字节，未命中'
          : '✓ getWebUserBaseInfo — 命中 ${hits.join("/")}',
    );
  }

  /// wupu.getUserLevelPrivilegePage → 等级（启发式 + 原始字段供诊断）
  static Future<(String, String)> level(String cookie) async {
    final r = await HuyaWup.call(
      servant: 'wupu',
      func: 'getUserLevelPrivilegePage',
      cookie: cookie,
      ua: 'webh5&1.0.0&huya',
      origin: 'https://hd.huya.com',
      referer: 'https://hd.huya.com/web/icenter-userlevel/index.html',
    );
    if (!r.ok) return ('', '✗ getUserLevelPrivilegePage — ${r.error}');

    for (final s in r.strings) {
      final m = RegExp(r'(?:Lv\.?|等级)\s*(\d{1,3})').firstMatch(s);
      if (m != null) {
        final n = int.tryParse(m.group(1)!) ?? 0;
        if (n > 0 && n <= 200) return (m.group(1)!, '✓ 等级来自文本 "$s"');
      }
    }
    final cands = r.ints.where((v) => v > 0 && v <= 200).toList();
    if (cands.isNotEmpty) {
      final pick = cands.first;
      return ('$pick', '· 等级启发式取 $pick（候选 ${cands.take(12).join(",")}）');
    }
    return ('', '· getUserLevelPrivilegePage — ${r.byteLength} 字节，无等级候选');
  }
}

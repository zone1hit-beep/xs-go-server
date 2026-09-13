// Mục ANIME của Trang chủ.
//
// Cột `is_anime` có từ trước nhưng CHƯA AI ĐỌC — Admin bật được mà app không
// bao giờ thấy. Nên Anime vắng mặt suốt: không phải quên làm giao diện, mà là
// không có đường đọc.
//
// Bộ lọc phải GIỐNG HỆT các mục công khai khác. Một cờ bật nhầm không được
// biến video riêng của học viên thành nội dung công khai.
import 'dart:convert';

import 'package:shelf/shelf.dart';
import 'package:test/test.dart';
import 'package:xs_go_server/ai.dart';
import 'package:xs_go_server/api.dart';
import 'package:xs_go_server/asr.dart';
import 'package:xs_go_server/db.dart';

void main() {
  late Db db;
  late Handler api;

  setUp(() {
    db = Db.open(':memory:');
    api = buildRouter(db, Ai(), Asr()).call;
  });
  tearDown(() => db.dispose());

  Future<List<dynamic>> layAnime() async {
    final r = await Future.sync(() =>
        api(Request('GET', Uri.parse('http://x/videos/anime'))));
    final j = jsonDecode(await r.readAsString()) as Map<String, dynamic>;
    return (j['videos'] as List?) ?? const [];
  }

  int taoVideo({
    bool anime = true,
    bool official = true,
    bool hidden = false,
    bool published = true,
    int? chuSoHuu,
  }) {
    final v = db.createVideo(
        title: 't', channel: 'c', level: 'N5',
        youtubeId: 'y${DateTime.now().microsecondsSinceEpoch}',
        official: official, ownerUserId: chuSoHuu);
    db.datMucTrangChu(v, anime: anime);
    if (published) db.datXuatBan(v, true);
    if (hidden) db.adminUpdateVideo(v, hidden: true);
    return v;
  }

  test('video được gắn cờ anime thì hiện ra', () async {
    taoVideo();
    expect((await layAnime()).length, 1);
  });

  test('KHÔNG gắn cờ thì không hiện', () async {
    taoVideo(anime: false);
    expect(await layAnime(), isEmpty);
  });

  test('chưa xuất bản thì KHÔNG hiện', () async {
    taoVideo(published: false);
    expect(await layAnime(), isEmpty);
  });

  test('video ẩn thì KHÔNG hiện', () async {
    taoVideo(hidden: true);
    expect(await layAnime(), isEmpty);
  });

  test('video RIÊNG của học viên KHÔNG bao giờ vào Anime', () async {
    final uid = db.createUser('a@b.c', 'x', 'vi', 'N5');
    taoVideo(chuSoHuu: uid, official: false);
    expect(await layAnime(), isEmpty,
        reason: 'một cờ bật nhầm không được biến video riêng thành công khai');
  });

  test('rỗng thì trả danh sách rỗng — app TỰ ẨN mục', () async {
    expect(await layAnime(), isEmpty);
  });

  test('sắp theo ngày xuất bản, mới nhất trước', () async {
    final a = taoVideo();
    await Future<void>.delayed(const Duration(milliseconds: 5));
    final b = taoVideo();
    final ds = await layAnime();
    expect(ds.length, 2);
    expect((ds.first as Map)['id'], b, reason: 'video mới hơn phải đứng trước');
    expect((ds.last as Map)['id'], a);
  });
}

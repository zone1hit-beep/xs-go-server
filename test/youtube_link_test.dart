import 'package:test/test.dart';
import 'package:xs_go_server/api.dart';

void main() {
  group('youtubeIdFromUserInput', () {
    const id = 'dQw4w9WgXcQ';
    test('nhận ID trơn và link YouTube thật', () {
      for (final ok in [
        id,
        'https://www.youtube.com/watch?v=$id',
        'https://youtube.com/watch?v=$id&t=30s',
        'https://m.youtube.com/watch?v=$id',
        'https://music.youtube.com/watch?v=$id&list=PL1234567890',
        'www.youtube.com/watch?v=$id',
        'https://youtu.be/$id',
        'https://youtu.be/$id?si=abc',
        'https://www.youtube.com/shorts/$id',
        'https://www.youtube.com/embed/$id',
        'https://www.youtube.com/live/$id',
        'https://www.youtube-nocookie.com/embed/$id',
        '  https://youtu.be/$id  ',
      ]) {
        expect(youtubeIdFromUserInput(ok), id, reason: ok);
      }
    });

    test('từ chối host khác, scheme lạ và ID sai độ dài', () {
      for (final bad in [
        'https://evil.example.com/watch?v=$id',
        'https://youtube.com.evil.example/watch?v=$id',
        'https://notyoutube.com/watch?v=$id',
        'http://169.254.169.254/latest/meta-data/',
        'http://localhost:8080/admin',
        'file:///etc/passwd',
        'javascript:alert(1)',
        'https://www.youtube.com/watch?v=short',
        'https://www.youtube.com/channel/UC1234567890',
        '',
      ]) {
        expect(youtubeIdFromUserInput(bad), isNull, reason: bad);
      }
    });
  });
}

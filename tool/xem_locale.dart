import 'package:xs_go_server/db.dart';
void main(List<String> a) {
  final db = Db.open(a.first);
  for (final r in db.raw('SELECT id, email, native_lang FROM users')) {
    print('  user ${r['id']} ${r['email']} → native_lang=${r['native_lang']}');
  }
  final v = db.raw('SELECT id, title, owner_user_id, requested_locale '
      'FROM videos WHERE owner_user_id IS NOT NULL');
  print('  video riêng: ${v.length}');
  for (final r in v) {
    print('    #${r['id']} "${r['title']}" chủ=${r['owner_user_id']} '
        'requested_locale=${r['requested_locale']}');
  }
  db.dispose();
}

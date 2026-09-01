import 'package:xs_go_server/db.dart';
void main(List<String> a) {
  final db = Db.open(a.isEmpty ? '/tmp/x.db' : a.first);
  for (final r in db.raw(
      'SELECT id, title, admin_pin_order FROM videos '
      'WHERE admin_pinned = 1 ORDER BY admin_pin_order')) {
    print('  #${r['admin_pin_order']}  ${r['title']}');
  }
  db.dispose();
}

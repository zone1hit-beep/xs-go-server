import 'package:xs_go_server/db.dart';
void main(List<String> a) {
  final db = Db.open(a[0]);          // mở = chạy migration
  print('  video_jobs sau khi mở: ${db.listVideoJobs().length} job');
  db.dispose();
}

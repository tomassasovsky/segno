import 'package:companion/app/app.dart';
import 'package:companion/bootstrap.dart';

Future<void> main() async {
  await bootstrap(() => const App());
}

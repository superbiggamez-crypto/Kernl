import 'package:kernl/services/audio_player_service.dart' as kernl;

void main() {
  print('ProcessingState values:');
  for (var v in kernl.ProcessingState.values) {
    print('  ${v.name}');
  }
}

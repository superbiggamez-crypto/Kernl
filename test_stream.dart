import 'package:kernl/services/extractor_service.dart' as kernl;

void main() async {
  final extractor = kernl.ExtractorService();
  await extractor.loadSettings();
  
  // Test search
  final results = await extractor.search('never gonna give you up');
  if (results.isNotEmpty) {
    final track = results.first;
    print('Track: ${track.title} by ${track.artist}');
    print('ID: ${track.id}');
    print('Source: ${track.source}');
    
    // Try to resolve stream
    try {
      final streamUrl = await extractor.resolveStreamUrl(track);
      print('Stream URL: ${streamUrl}');
    } catch (e) {
      print('Error resolving stream: $e');
    }
  } else {
    print('No results');
  }
}

import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

class RecordedRequest {
  RecordedRequest({
    required this.url,
    required this.headers,
    required this.body,
  });

  final Uri url;
  final Map<String, String> headers;
  final String body;

  Map<String, dynamic> get json => jsonDecode(body) as Map<String, dynamic>;
}

class FakeHttpClient extends http.BaseClient {
  FakeHttpClient(this.responses);

  final List<http.Response> responses;
  final List<RecordedRequest> requests = [];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final body = request is http.Request ? request.body : '';
    requests.add(
      RecordedRequest(
        url: request.url,
        headers: Map<String, String>.from(request.headers),
        body: body,
      ),
    );
    final response = responses.isEmpty
        ? http.Response('{}', 500)
        : responses.removeAt(0);
    return http.StreamedResponse(
      Stream<Uint8List>.value(utf8.encode(response.body)),
      response.statusCode,
      headers: response.headers,
      reasonPhrase: response.reasonPhrase,
    );
  }
}

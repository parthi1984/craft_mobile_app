import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

class ApiService {
  final String base = "http://10.0.2.2:8000"; // Android emulator -> host machine. Use proper host on device.
  final storage = FlutterSecureStorage();

  Future<Map> register(String username, String email, String password) async {
    var res = await http.post(Uri.parse("$base/auth/register"), headers: {"Content-Type": "application/json"}, body: jsonEncode({"username": username, "email": email, "password": password}));
    return jsonDecode(res.body);
  }

  Future<Map> login(String usernameOrEmail, String password) async {
    var res = await http.post(Uri.parse("$base/auth/login"), headers: {"Content-Type": "application/json"}, body: jsonEncode({"username": usernameOrEmail, "email": usernameOrEmail, "password": password}));
    var body = jsonDecode(res.body);
    if (body['access_token'] != null) {
      await storage.write(key: "jwt", value: body['access_token']);
    }
    return body;
  }

  Future<List> listProducts() async {
    var res = await http.get(Uri.parse("$base/products"));
    return List.from(jsonDecode(res.body));
  }

  Future<Map> getPresign(String filename, String contentType) async {
    var url = Uri.parse("$base/upload/presign?filename=$filename&content_type=$contentType");
    var res = await http.get(url);
    return jsonDecode(res.body);
  }

  Future<void> uploadToPresignedUrl(String url, File file, String contentType) async {
    var bytes = await file.readAsBytes();
    await http.put(Uri.parse(url), headers: {"Content-Type": contentType}, body: bytes);
  }

  Future<Map> uploadLocal(String urlPath, File file) async {
    var token = await storage.read(key: "jwt");
    var uri = Uri.parse(base + urlPath);
    var request = http.MultipartRequest('POST', uri);
    request.files.add(await http.MultipartFile.fromPath('file', file.path));
    if (token != null) request.headers['Authorization'] = "Bearer $token";
    var streamed = await request.send();
    var resp = await http.Response.fromStream(streamed);
    return jsonDecode(resp.body);
  }

  Future<Map> createProduct(String title, String desc, int priceCents) async {
    var token = await storage.read(key: "jwt");
    var res = await http.post(Uri.parse("$base/products"), headers: {"Content-Type": "application/json", if (token != null) "Authorization": "Bearer $token"}, body: jsonEncode({"title": title, "description": desc, "price_cents": priceCents}));
    return jsonDecode(res.body);
  }

  Future<Map> attachImage(int productId, String imageUrl) async {
    var token = await storage.read(key: "jwt");
    var res = await http.post(Uri.parse("$base/products/$productId/attach-image"), headers: {"Content-Type": "application/json", if (token != null) "Authorization": "Bearer $token"}, body: jsonEncode({"image_url": imageUrl}));
    return jsonDecode(res.body);
  }

  Future<Map> createOrder(int productId) async {
    var token = await storage.read(key: "jwt");
    var res = await http.post(Uri.parse("$base/orders/create?product_id=$productId"), headers: {"Content-Type": "application/json", if (token != null) "Authorization": "Bearer $token"});
    return jsonDecode(res.body);
  }

  Future<Map> getStripeConfig() async {
    var res = await http.get(Uri.parse("$base/stripe/config"));
    return jsonDecode(res.body);
  }
}
import 'dart:io';
import 'package:flutter/material.dart';
import 'services/api.dart';
import 'package:image_picker/image_picker.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter_stripe/flutter_stripe.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(MyApp());
}

class MyApp extends StatefulWidget {
  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> {
  final ApiService api = ApiService();
  bool stripeInitialized = false;

  @override
  void initState() {
    super.initState();
    _initStripe();
  }

  _initStripe() async {
    try {
      final cfg = await api.getStripeConfig();
      final publishableKey = cfg['publishable_key'];
      if (publishableKey != null && publishableKey.isNotEmpty) {
        Stripe.publishableKey = publishableKey;
        // If required: Stripe.merchantIdentifier = 'merchant.com.example';
        await Stripe.instance.applySettings();
        setState(() {
          stripeInitialized = true;
        });
      }
    } catch (e) {
      print("Failed to init Stripe: $e");
    }
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Handcraft',
      home: ProductFeed(api: api, stripeInitialized: stripeInitialized),
    );
  }
}

class ProductFeed extends StatefulWidget {
  final ApiService api;
  final bool stripeInitialized;
  ProductFeed({required this.api, required this.stripeInitialized});
  @override
  _ProductFeedState createState() => _ProductFeedState();
}

class _ProductFeedState extends State<ProductFeed> {
  List products = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  _load() async {
    var res = await widget.api.listProducts();
    setState(() {
      products = res;
    });
  }

  _openUpload() async {
    final picker = ImagePicker();
    final XFile? image = await picker.pickImage(source: ImageSource.gallery, imageQuality: 80);
    if (image == null) return;
    String filename = DateTime.now().millisecondsSinceEpoch.toString() + ".jpg";
    var presign = await widget.api.getPresign(filename, "image/jpeg");
    String imageUrl = "";
    if (presign['upload_type'] == 's3') {
      await widget.api.uploadToPresignedUrl(presign['url'], File(image.path), 'image/jpeg');
      imageUrl = presign['public_url'];
    } else {
      var uploadResp = await widget.api.uploadLocal(presign['url'], File(image.path));
      imageUrl = uploadResp['public_url'];
    }
    var created = await widget.api.createProduct("My Handcraft", "Description", 5000);
    await widget.api.attachImage(created['id'], imageUrl);
    _load();
  }

  _payWithStripe(Map product) async {
    if (!widget.stripeInitialized) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text("Payment not initialized")));
      return;
    }
    // create order and get client_secret
    var resp = await widget.api.createOrder(product['id']);
    var clientSecret = resp['client_secret'];
    try {
      // Initialize payment sheet
      await Stripe.instance.initPaymentSheet(
        params: SetupPaymentSheetParameters(
          paymentIntentClientSecret: clientSecret,
          merchantDisplayName: 'Handcraft',
        ),
      );

      // Present payment sheet
      await Stripe.instance.presentPaymentSheet();
      // Payment successful
      showDialog(context: context, builder: (_) => AlertDialog(title: Text("Payment"), content: Text("Payment successful!")));
    } on Exception catch (e) {
      // Handle error
      showDialog(context: context, builder: (_) => AlertDialog(title: Text("Payment failed"), content: Text(e.toString())));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text("Handcraft Feed"),
        actions: [
          IconButton(onPressed: _openUpload, icon: Icon(Icons.add_a_photo)),
        ],
      ),
      body: GridView.builder(
        padding: EdgeInsets.all(8),
        itemCount: products.length,
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 2, childAspectRatio: 0.8),
        itemBuilder: (context, i) {
          var p = products[i];
          return Card(
            child: Column(
              children: [
                Expanded(
                  child: p['image_url'] != null
                      ? CachedNetworkImage(imageUrl: p['image_url'], fit: BoxFit.cover, width: double.infinity)
                      : Container(color: Colors.grey[300]),
                ),
                ListTile(
                  title: Text(p['title']),
                  subtitle: Text("\$${(p['price_cents']/100).toStringAsFixed(2)}"),
                  trailing: ElevatedButton(
                    child: Text("Buy"),
                    onPressed: () async {
                      if (!widget.stripeInitialized) {
                        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text("Stripe not initialized")));
                        return;
                      }
                      await _payWithStripe(p);
                      _load();
                    },
                  ),
                )
              ],
            ),
          );
        },
      ),
    );
  }
}
# document_store_client

Data client for the JSON documents and the folders the app keeps on the device,
in its support folder. A document whose write is cut short stays as it was, and
one that cannot be read is moved aside, not overwritten.

`package:document_store_client/testing.dart` has a fake that keeps documents in
memory and folders where a test says.

## Testing

```sh
flutter test
```

## License

Part of [Segno](../../../../README.md), licensed under the GNU General Public License
v3.0 or later. See [LICENSE](../../../../LICENSE).

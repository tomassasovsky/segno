# discovery_client

Data client that finds the consoles that announce `_segno._tcp`, and gives the
address of version 4 of each when it has one. It looks only while somebody
listens.

`package:discovery_client/testing.dart` has a fake that finds what a test says.

## Testing

```sh
flutter test
```

## License

Part of [Segno](../../../../README.md), licensed under the GNU General Public License
v3.0 or later. See [LICENSE](../../../../LICENSE).

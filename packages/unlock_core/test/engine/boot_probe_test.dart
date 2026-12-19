import 'package:test/test.dart';
import 'package:unlock_core/engine.dart';

import 'fakes.dart';

final class FakeProbe implements BootProbe {
  FakeProbe(this.server);

  final FakeServer server;
  final urls = <Uri>[];
  final pinged = <String>[];

  @override
  Future<bool> http(Uri url, Duration timeout) async {
    urls.add(url);
    return server.booted;
  }

  @override
  Future<bool> ping(String host, Duration timeout) async {
    pinged.add(host);
    return server.booted;
  }
}

void main() {
  Future<(FakeProbe, List<HostEvent>)> run(Host Function(World w) host) async {
    final w = World();
    final probe = FakeProbe(w.server);
    final engine = UnlockEngine(
      reachability: w.reach,
      ssh: w.ssh,
      bootProbe: probe,
      clock: w.clock,
    );
    return (probe, await runAll(engine, [w.plan(host(w))]));
  }

  test('https check confirms the boot with any answer', () async {
    final (probe, events) = await run(
      (w) => w.host(check: PostBootCheck.https, postbootPort: 443),
    );
    expect(resultOf(events), FinalState.unlocked, reason: messages(events));
    expect(probe.urls.toSet(), {Uri.parse('https://srv0:443/')});
  });

  test('icmp check pings the post-boot host', () async {
    final (probe, events) = await run(
      (w) => w.host(check: PostBootCheck.icmp, postbootHost: 'srv0.lan'),
    );
    expect(resultOf(events), FinalState.unlocked, reason: messages(events));
    expect(probe.pinged.toSet(), {'srv0.lan'});
  });

  test('icmp needs a post-boot host of its own', () {
    final w = World();
    expect(w.host(check: PostBootCheck.icmp).validate(), hasLength(1));
    expect(
      w.host(check: PostBootCheck.icmp, postbootHost: 'other').validate(),
      isEmpty,
    );
  });
}

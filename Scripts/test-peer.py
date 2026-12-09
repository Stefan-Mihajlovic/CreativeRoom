"""Run with a built helper path. Only synthetic data and ephemeral identities are used."""
import argparse, base64, json, os, queue, secrets, subprocess, threading

parser = argparse.ArgumentParser()
parser.add_argument("helper")
parser.add_argument("--relay-only", action="store_true")
args = parser.parse_args()
children = []

class Peer:
    def __init__(self, setup):
        env = dict(os.environ)
        if args.relay_only:
            env['CREATIVEROOM_TEST_RELAY_ONLY'] = '1'
        self.process = subprocess.Popen([args.helper], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, env=env)
        children.append(self.process)
        self.events = queue.Queue()
        def read():
            for line in self.process.stdout:
                self.events.put(json.loads(line))
        threading.Thread(target=read, daemon=True).start()
        self.send(setup)
    def send(self, obj):
        self.process.stdin.write(json.dumps(obj)+'\n')
        self.process.stdin.flush()
    def next(self, kind):
        event = self.events.get(timeout=48)
        assert event['kind'] == kind, (kind, event.get('kind'), event.get('detail'))
        return event

try:
    secret = secrets.token_hex(16)
    identity = secrets.token_hex(32)
    comment_secret = secrets.token_hex(16)
    host = Peer(dict(kind='host',secret=secret,commentSecret=comment_secret,identityKey=identity))
    ticket = host.next('ready')
    if args.relay_only:
        assert ticket['relay'], 'No Internet relay reached'
    guests = []
    for n in range(2):
        g = Peer(dict(kind='join',secret=secret,route=ticket['route']))
        peer = host.next('up')['id']
        owner = g.next('up')['id']
        g.send(dict(id=owner,packet=dict(edit=n)))
        assert host.next('message')['packet'] == dict(edit=n)
        guests.append((g,peer))
    for g,peer in guests:
        host.send(dict(id=peer,packet=dict(document='synthetic shared canvas')))
        assert g.next('message')['packet']['document'] == 'synthetic shared canvas'
    # Already-compressed image files can be incompressible. Check all bytes
    # in both directions with the negotiated binary framing over a real relay.
    image = os.urandom(2 << 20)
    guest, peer_id = guests[0]
    for sender, receiver, recipient in [(host, guest, peer_id), (guest, host, owner)]:
        for offset in range(0, len(image), 256 << 10):
            part = image[offset:offset + (256 << 10)]
            block = dict(index=0, offset=offset, total=len(image), data=base64.b64encode(part).decode())
            sender.send(dict(id=recipient, binaryMedia=True, packet=dict(mediaBlock={"_0": block})))
        received = bytearray()
        while len(received) < len(image):
            block = receiver.next('message')['packet']['mediaBlock']['_0']
            assert block['offset'] == len(received) and block['total'] == len(image)
            received.extend(base64.b64decode(block['data'], validate=True))
        assert received == image
    bad = Peer(dict(kind='join',secret=secrets.token_hex(16),route=ticket['route']))
    bad.next('error')
    assert host.events.empty()
    for capability in (secret, comment_secret):
        probe = Peer(dict(kind='probe',secret=capability,route=ticket['route']))
        assert probe.next('status')['online']
        probe.process.stdin.close()
        probe.process.wait(timeout=10)
        assert host.events.empty(), 'A presence check must not join the room'
    host.process.stdin.close()
    host.process.wait(timeout=10)
    for g,_ in guests:
        g.next('down')
    restarted = Peer(dict(kind='host',secret=secret,commentSecret=comment_secret,identityKey=identity))
    new_ticket = restarted.next('ready')
    assert json.loads(new_ticket['route'])['id'] == json.loads(ticket['route'])['id']
    # Deliberately reuse the OLD route after the first endpoint was fully destroyed.
    probe = Peer(dict(kind='probe',secret=secret,route=ticket['route']))
    assert probe.next('status')['online']
    assert restarted.events.empty()
    returning = Peer(dict(kind='join',secret=comment_secret,route=ticket['route']))
    assert restarted.next('up')['commenter']
    owner = returning.next('up')['id']
    returning.send(dict(id=owner,packet=dict(comment='back through saved invite')))
    assert restarted.next('message')['packet']['comment'] == 'back through saved invite'
    print('PASS: simultaneous editors, bidirectional edits, invalid invite, authenticated status, host restart and saved comment invite', flush=True)
finally:
    for proc in children:
        proc.terminate()
    for proc in children:
        proc.wait(timeout=5)

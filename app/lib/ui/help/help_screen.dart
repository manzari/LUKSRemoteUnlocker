import 'package:material_ui/material_ui.dart';

/// In-app help; the server setup part is the same as docs/server-setup.md.
class HelpScreen extends StatelessWidget {
  const HelpScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    Widget section(String text) => Padding(
      padding: const EdgeInsets.only(top: 32),
      child: Text(
        text,
        style: theme.textTheme.titleLarge?.copyWith(
          color: theme.colorScheme.primary,
        ),
      ),
    );
    Widget heading(String text) => Padding(
      padding: const EdgeInsets.only(top: 24, bottom: 8),
      child: Text(text, style: theme.textTheme.titleMedium),
    );
    Widget code(String text) => Container(
      width: double.infinity,
      margin: const EdgeInsets.symmetric(vertical: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(8),
      ),
      child: SelectableText(
        text,
        style: theme.textTheme.bodySmall?.copyWith(fontFamily: 'monospace'),
      ),
    );
    Widget step(int number, String text) => Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 24, child: Text('$number.')),
          Expanded(child: Text(text)),
        ],
      ),
    );
    Widget result(String state, String text) => Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(state, style: theme.textTheme.titleSmall),
          const SizedBox(height: 2),
          Text(text),
        ],
      ),
    );
    return Scaffold(
      appBar: AppBar(title: const Text('Help')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
        children: [
          section('First steps in the app'),
          step(
            1,
            'Credentials: generate an SSH key and put its public line on the '
                'server, as described under Server setup.',
          ),
          step(
            2,
            'Credentials: add the disk passphrase the server asks for at boot.',
          ),
          step(
            3,
            'Hosts: add the server with its pre-boot address, the SSH key and '
                'the passphrase.',
          ),
          step(
            4,
            'Hosts: tap the lock of a server, or Unlock all. One vault unlock '
                'covers the whole run.',
          ),
          section('How an unlock works'),
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text('For each server the app'),
          ),
          step(1, 'waits until the pre-boot SSH port answers,'),
          step(2, 'checks the pinned host key and stops if it changed,'),
          step(3, 'logs in with the SSH key of that server,'),
          step(
            4,
            'hands the disk passphrase to the unlock command and reads its '
                'result,',
          ),
          step(
            5,
            'confirms the boot: the booted system has to answer with a '
                'different SSH host key than the pre-boot one.',
          ),
          section('Server setup'),
          heading('1. Dropbear in the initramfs'),
          const Text(
            'On Debian or Ubuntu install dropbear-initramfs, then set the '
            'options in /etc/dropbear/initramfs/dropbear.conf:',
          ),
          code(
            'DROPBEAR_OPTIONS="-p 2222 -s -j -k -I 180 -c cryptroot-unlock"',
          ),
          const Text('Rebuild the initramfs afterwards:'),
          code('update-initramfs -u'),
          heading('2. Pin the pre-boot host key'),
          const Text(
            'Print the fingerprint of the Dropbear host key on the server and '
            'paste it into the host form, or confirm it on the first connect:',
          ),
          code(
            'dropbearkey -y -f /etc/dropbear/initramfs/dropbear_ed25519_host_key',
          ),
          heading('3. A LUKS key slot for remote unlock'),
          const Text(
            'Add a dedicated passphrase in its own LUKS key slot for remote '
            'unlock, so a lost phone means removing one slot:',
          ),
          code('cryptsetup luksAddKey /dev/<disk>'),
          heading('4. One SSH key per device'),
          const Text(
            'Generate a separate SSH key on each device and add its public '
            'key to /etc/dropbear/initramfs/authorized_keys, so one device can '
            'be revoked by removing its line. Run update-initramfs -u again '
            'after changing that file.',
          ),
          heading('5. The setup tool'),
          const Text(
            'The script server/luks-unlock-setup from the source repository '
            'checks the setup. Run it as root on the server; it changes '
            'nothing:',
          ),
          code('./luks-unlock-setup check'),
          const Text(
            'It also creates the SSH key and the passphrase for one device, '
            'asks before each change and shows each once as a QR code, '
            'followed by the host code:',
          ),
          code('./luks-unlock-setup device'),
          const Text(
            'Scan the key and the passphrase under Credentials, then the '
            'host code under Hosts, Add host, Scan QR code.',
          ),
          section('When a run stops'),
          result(
            'Pre-boot timeout',
            'The pre-boot SSH port did not answer in time. Check the address '
                'and the port, and that Dropbear is part of the initramfs.',
          ),
          result(
            'Host key mismatch',
            'The server presented another key than the pinned one, so nothing '
                'was sent. If the Dropbear host key was replaced on purpose, '
                'pin the new one in the host form.',
          ),
          result(
            'Auth failed',
            'The server refused the login. Check that the public line of the '
                'key is in authorized_keys and that the initramfs was rebuilt '
                'after adding it.',
          ),
          result(
            'Wrong passphrase',
            'The server rejected the passphrase. The app does not try again '
                'on its own, because Debian allows three tries by default.',
          ),
          result(
            'Unlocked, boot not confirmed',
            'The passphrase was accepted, but the booted system did not '
                'answer in time, or the post-boot check of the host is off.',
          ),
          result(
            'Already up',
            'The server answered with its post-boot host key, so nothing was '
                'sent.',
          ),
        ],
      ),
    );
  }
}

import os
from pathlib import Path
import subprocess
import tempfile
import unittest


CHECKER = Path(__file__).with_name('ssh-server-security-check.sh')


class SshSecurityCheck(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = root = Path(tmp.name)
        self.bin = root / 'bin'
        self.bin.mkdir()
        dropins = root / 'sshd_config.d'
        dropins.mkdir()
        config = root / 'sshd_config'
        config.write_text('PasswordAuthentication no\n')
        self.env = dict(os.environ, HOME=str(root), XDG_CACHE_HOME=str(root / 'cache'),
                        PATH=f'{self.bin}:/usr/bin:/bin', SSHSEC_CHECK='1', SSHSEC_TTL='3600',
                        SSHSEC_CFG_FILE=str(config), SSHSEC_CFG_DIR=str(dropins), TEST_OS='Linux')
        self.stub('id', 'echo 501')
        self.stub('uname', 'case "$1" in -n) echo gpu-test;; -s) echo "$TEST_OS";; esac')
        self.stub('sshd', 'exit 1')  # Only the sudo stub should emit config.
        self.stub('sudo', '''
            case "$TEST_OS" in
                Linux)
                    [ "$#" = 6 ] && [ "$1 $2" = '-n -k' ] &&
                        [ "${3##*/} $4 $5 $6" = 'sshd -T -f /etc/ssh/sshd_config' ] || exit 1;;
                Darwin)
                    [ "$#" = 3 ] && [ "$1 ${2##*/} $3" = '-n sshd -T' ] || exit 1;;
            esac
            printf '%s\\n' 'passwordauthentication no' 'kbdinteractiveauthentication no' \
                'permitrootlogin no' 'pubkeyauthentication yes'
        ''')

    def stub(self, name, body):
        path = self.bin / name
        path.write_text('#!/bin/sh\n' + body + '\n')
        path.chmod(0o755)

    def run_check(self):
        return subprocess.check_output(['sh', CHECKER], env=self.env, text=True)

    def test_managed_linux_grant(self):
        self.assertIn('on gpu-test (live sshd -T)', self.run_check())

    def test_darwin_keeps_existing_grant(self):
        self.env['TEST_OS'] = 'Darwin'
        self.assertIn('on gpu-test (live sshd -T)', self.run_check())

    def test_failed_parse_discards_partial_output_even_from_cache(self):
        self.stub('sudo', 'exit 1')
        self.stub('awk', "printf '%s\\n' 'passwordauthentication no'; exit 2")
        fresh = self.run_check()
        self.assertIn('could not verify', fresh)
        self.assertNotIn('(default)', fresh)
        self.assertNotIn('security OK', fresh)
        self.stub('awk', 'exit 0')  # A new parse would not produce the same result.
        self.assertEqual(fresh, self.run_check())


if __name__ == '__main__':
    unittest.main()

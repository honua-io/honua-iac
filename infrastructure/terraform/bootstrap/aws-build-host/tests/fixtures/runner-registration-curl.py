#!/usr/bin/python3
import json, os, pathlib, sys
args = sys.argv[1:]
url = args[-1]
root = pathlib.Path(os.environ['TEST_ROOT'])
with (root / 'requests').open('a') as log: log.write(url + '\n')
if '-X' in args and args[args.index('-X') + 1] == 'DELETE':
    print(os.environ.get('DELETE_STATUS', '204'), end='')
    sys.exit(0)
if url.endswith('/latest/api/token'):
    print('token'); sys.exit(0)
if url.endswith('/latest/meta-data/instance-id'):
    print('i-abc123'); sys.exit(0)
if url.endswith('/generate-jitconfig'):
    (root / 'jit-request').write_text(args[args.index('-d') + 1])
    print(json.dumps({'runner': {'id': json.loads(os.environ.get('RUNNER_ID', '123'))},
                      'encoded_jit_config': 'test-jit'})); sys.exit(0)
page = root / (('heavy-page-' if '/runner-groups/43/' in url else 'page-') + url.rsplit('page=', 1)[-1])
print(page.read_text() if page.exists() else '{"runners": []}')

"""V2 web pairing, strictly limited to approved origins and an authenticated owner."""
import datetime as dt
import json
import hour_counter as core

PRODUCTION_ORIGIN = 'https://app.exemplo.com.br'

class IncompatibleAccount(core.SafeError):
    pass

def make_web_handler(
    legacy_handler,
    authorization,
    verify_user,
    device_id,
    allowed_origins=None,
    sync_state_provider=None,
    passive_provider=None,
):
    origins = set(allowed_origins or {PRODUCTION_ORIGIN})

    class WebHandler(legacy_handler):
        def _web_reply(self, code, payload):
            body = json.dumps(payload, separators=(',', ':')).encode('utf-8')
            self.send_response(code)
            origin = self.headers.get('Origin')
            if origin in origins:
                self.send_header('Access-Control-Allow-Origin', origin)
            self.send_header('Vary', 'Origin')
            self.send_header('Access-Control-Allow-Headers', 'Authorization, Content-Type')
            self.send_header('Access-Control-Allow-Methods', 'POST, OPTIONS')
            self.send_header('Access-Control-Allow-Private-Network', 'true')
            self.send_header('Cache-Control', 'no-store')
            self.send_header('Content-Type', 'application/json')
            self.send_header('Content-Length', str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def _valid_origin(self):
            return self.headers.get('Origin') in origins and self.headers.get('Host') == '127.0.0.1:' + str(self.server.server_port)

        def do_OPTIONS(self):
            if not self.path.startswith('/v2/'):
                return super().do_OPTIONS()
            self._web_reply(200 if self._valid_origin() else 403, {})

        def do_POST(self):
            if not self.path.startswith('/v2/'):
                return super().do_POST()
            # Bound reads and reject malformed bodies before authentication or mutation.
            self.connection.settimeout(3)
            try:
                size = int(self.headers.get('Content-Length', '0'))
                if size < 0 or size > 4096 or self.headers.get('Transfer-Encoding'):
                    return self._web_reply(413, {'ok': False, 'state': 'invalidRequest'})
                raw = self.rfile.read(size)
                if not self._valid_origin():
                    return self._web_reply(403, {'ok': False, 'state': 'originDenied'})
                if self.headers.get('Content-Type', '').split(';')[0] != 'application/json':
                    return self._web_reply(400, {'ok': False, 'state': 'invalidRequest'})
                body = json.loads(raw)
                if not isinstance(body, dict):
                    raise ValueError()
            except (ValueError, OSError):
                return self._web_reply(400, {'ok': False, 'state': 'invalidRequest'})
            try:
                bearer = self.headers.get('Authorization', '')
                user = verify_user(bearer[7:]) if bearer.startswith('Bearer ') and len(bearer) <= 16384 else None
                if not user:
                    return self._web_reply(401, {'ok': False, 'state': 'sessionExpired'})
                current = authorization.status()
                if current.get('user_id') and current['user_id'] != user:
                    return self._web_reply(403, {'ok': False, 'state': 'incompatibleAccount'})
                if self.path == '/v2/device/prepare':
                    if body.get('consent') is not True:
                        return self._web_reply(400, {'ok': False, 'state': 'needsConsent'})
                    result = authorization.prepare(user, device_id)
                elif self.path == '/v2/device/activate':
                    result = authorization.activate(body.get('attempt_id'))
                elif self.path == '/v2/device/status':
                    if current.get('state') == 'active':
                        authorization.load_session().heartbeat()
                    result = authorization.status()
                    result['sync_state'] = (
                        sync_state_provider() if sync_state_provider else 'unknown'
                    )
                elif self.path in ('/v2/device/passive-overlaps',
                                   '/v2/device/passive-overlaps/choose'):
                    if current.get('state') != 'active' or not passive_provider:
                        return self._web_reply(403, {'ok': False, 'state': 'unavailable'})
                    try:
                        day = dt.date.fromisoformat(body['day']).isoformat()
                        if self.path.endswith('/choose') and (
                                type(body.get('id')) is not int or
                                body.get('choice') not in ('foreground', 'media')):
                            raise ValueError()
                    except (ValueError, KeyError, TypeError):
                        return self._web_reply(400, {'ok': False, 'state': 'invalidRequest'})
                    result = passive_provider(
                        'choose' if self.path.endswith('/choose') else 'list',
                        dict(body, day=day))
                    result = dict(result, ok=True, protocol=2)
                else:
                    return self._web_reply(404, {'ok': False, 'state': 'unsupported'})
                return self._web_reply(200, result)
            except IncompatibleAccount:
                return self._web_reply(
                    403,
                    {'ok': False, 'state': 'incompatibleAccount'},
                )
            except core.SafeError:
                # Never return exception text that might contain provider payloads.
                try:
                    state = authorization.status().get('state')
                except core.SafeError:
                    state = 'technicalError'
                return self._web_reply(409 if state == 'revoked' else 503, {'ok': False, 'state': 'revoked' if state == 'revoked' else 'technicalError'})
            except ValueError:
                return self._web_reply(409, {'ok': False, 'state': 'periodUnavailable'})
    return WebHandler

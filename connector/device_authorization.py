"""Independent, revocable device credential. Browser refresh tokens never enter here."""
import datetime as dt
import hashlib
import json
import os
from pathlib import Path
import secrets
import threading
import time
import uuid
import hour_counter as core


class DeviceAuthorization:
    def __init__(self, state_dir, protect, unprotect, request, clock=time.time):
        self.path = Path(state_dir) / 'device-authorization.bin'
        self.protect, self.unprotect, self.request, self.clock = protect, unprotect, request, clock
        self.lock = threading.RLock()

    def _read(self):
        if not self.path.exists():
            return None
        try:
            data = json.loads(self.unprotect(self.path.read_bytes()))
            if not isinstance(data, dict) or not all(data.get(k) for k in ('user_id', 'device_id', 'state')):
                raise ValueError()
            if data['state'] not in ('pending', 'active', 'revoked'):
                raise ValueError()
            if data['state'] != 'revoked':
                if not all(isinstance(data.get(k), str) and data[k] for k in ('attempt_id', 'secret')):
                    raise ValueError()
                if not isinstance(data.get('expires_at'), (int, float)):
                    raise ValueError()
            if data['state'] == 'active' and not data.get('credential_id'):
                raise ValueError()
            return data
        except (OSError, ValueError, KeyError, TypeError):
            raise core.SafeError('Vínculo local inválido. Use o suporte; a conta não foi alterada.') from None

    def _write(self, data):
        self.path.parent.mkdir(parents=True, exist_ok=True)
        temporary = self.path.with_suffix('.tmp')
        temporary.write_bytes(self.protect(json.dumps(data, separators=(',', ':')).encode('utf-8')))
        os.replace(temporary, self.path)

    def prepare(self, user_id, device_id):
        with self.lock:
            data = self._read()
            if data and (data['user_id'] != user_id or data['device_id'] != device_id):
                raise core.SafeError('Este computador está vinculado a outra conta.')
            if data and data['state'] == 'pending' and data['expires_at'] <= self.clock():
                # An activation may have committed before its response was lost.
                # Never discard the only secret until the server confirms expiry.
                result = self.request('activate_capture_device', dict(p_device=device_id, p_attempt=data['attempt_id'], p_secret=data['secret']))
                if isinstance(result, dict) and result.get('ok') is False and result.get('state') in ('expired', 'unauthorized'):
                    data = None
                else:
                    self._accept_activation(data, result)
            if not data or data['state'] == 'revoked' or (data['state'] == 'pending' and data['expires_at'] <= self.clock()):
                data = dict(user_id=user_id, device_id=device_id, state='pending',
                            attempt_id=str(uuid.uuid4()), secret=secrets.token_urlsafe(32), expires_at=self.clock()+300)
                self._write(data)
            return dict(protocol=2, device_id=device_id, attempt_id=data['attempt_id'],
                        secret_hash=hashlib.sha256(data['secret'].encode()).hexdigest(),
                        expires_at=dt.datetime.fromtimestamp(data['expires_at'], dt.timezone.utc).isoformat())

    def activate(self, attempt_id):
        with self.lock:
            data = self._read()
            if not data or data.get('attempt_id') != attempt_id or data['state'] == 'revoked':
                raise core.SafeError('Tentativa de vínculo inválida. Inicie novamente pelo site.')
            result = self.request('activate_capture_device', dict(p_device=data['device_id'], p_attempt=attempt_id, p_secret=data['secret']))
            self._accept_activation(data, result)
            return self.status()

    def _accept_activation(self, data, result):
        self._check(result)
        if result.get('user_id') != data['user_id'] or result.get('device_id') != data['device_id'] or not result.get('credential_id'):
            raise core.SafeError('A conta autorizada não corresponde à tentativa local.')
        data.update(state='active', credential_id=result['credential_id'])
        self._write(data)

    def _check(self, result):
        if not isinstance(result, dict) or result.get('ok') is not True:
            state = result.get('state') if isinstance(result, dict) else None
            if state == 'revoked':
                self.mark_revoked()
            messages = {'revoked': 'Vínculo revogado. Autorize novamente pelo site.',
                        'inactive': 'A conta está inativa. A sincronização foi suspensa.',
                        'expired': 'A tentativa expirou. Inicie o vínculo novamente.',
                        'unauthorized': 'Credencial do agente não autorizada.'}
            raise core.SafeError(messages.get(state, 'Não foi possível autorizar o agente. Tente novamente.'))

    def mark_revoked(self):
        with self.lock:
            data = self._read()
            if data:
                data.pop('secret', None)
                data['state'] = 'revoked'
                self._write(data)

    def status(self):
        with self.lock:
            data = self._read()
            if not data:
                return dict(protocol=2, ok=False, state='unpaired')
            return dict(protocol=2, ok=data['state']=='active', state=data['state'],
                        user_id=data['user_id'], device_id=data['device_id'], credential_id=data.get('credential_id'),
                        last_sync_at=data.get('last_sync_at'))

    def load_session(self):
        with self.lock:
            data = self._read()
            if not data or data['state'] != 'active':
                raise core.SafeError('Autorize este computador pelo site para sincronizar.')
            return DeviceSession(self, data)


class DeviceSession:
    def __init__(self, owner, data):
        self.owner = owner
        self.user_id, self.device_id = data['user_id'], data['device_id']
        self.credential_id = data['credential_id']

    def _call(self, name, **body):
        with self.owner.lock:
            data = self.owner._read()
            if not data or data['state'] != 'active' or data.get('credential_id') != self.credential_id:
                raise core.SafeError('O vínculo do agente mudou; aguarde a próxima sincronização.')
            result = self.owner.request(name, dict(p_credential=self.credential_id, p_secret=data['secret'], **body))
            self.owner._check(result)
            if name in ('ingest_device_activity_day', 'ingest_device_activity_segments_v2'):
                data['last_sync_at'] = dt.datetime.fromtimestamp(self.owner.clock(), dt.timezone.utc).isoformat()
                self.owner._write(data)
            return result

    def heartbeat(self):
        result = self._call('capture_device_heartbeat')
        if result.get('user_id') != self.user_id or result.get('device_id') != self.device_id:
            raise core.SafeError('Resposta de autorização incompatível com este computador.')
        return result

    def _device(self, device):
        if device != self.device_id:
            raise core.SafeError('Não é permitido sincronizar outro computador.')

    def sync(self, device, day, captured, rows):
        self._device(device)
        return self._call('ingest_device_activity_day', p_day=day.isoformat(), p_captured_at=captured, p_rows=rows)['result']

    def sync_segments_v2(self, device, captured, segments):
        self._device(device)
        return self._call('ingest_device_activity_segments_v2', p_captured_at=captured, p_segments=segments)['result']

    def close_completed_months(self):
        return self._call('close_device_activity_months')['result']

    def sync_daily_urls(self, device, day, captured, rows):
        self._device(device)
        return self._call('ingest_device_activity_daily_urls',
                          p_day=day.isoformat(), p_captured_at=captured,
                          p_rows=rows)['result']

    def sync_segment_urls(self, device, captured, rows):
        self._device(device)
        return self._call('ingest_device_activity_segment_urls',
                          p_captured_at=captured, p_rows=rows)['result']

    def sync_operation(self, device, day, captured, rows):
        self._device(device)
        return self._call('ingest_device_activity_operation',
                          p_day=day.isoformat(), p_captured_at=captured,
                          p_rows=rows)['result']

    def sync_descriptions(self, device, day, generated_at, rows):
        self._device(device)
        return self._call('ingest_device_activity_descriptions',
                          p_day=day.isoformat(), p_generated_at=generated_at,
                          p_rows=rows)['result']

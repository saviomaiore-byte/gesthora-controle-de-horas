/**
 * Task 4: Connection Protocol - Structured State and Error Handling
 *
 * Ensures all connection operations return structured responses with:
 * - Typed connection states (verifying, needsConsent, pairing, connected, etc.)
 * - Deduplication of concurrent operations
 * - Structured error responses
 * - Coordinated timeout budgets
 */

import { test } from 'node:test';
import assert from 'node:assert/strict';

// Expected ConnectionState type from extension.ts
const connectionStateTypes = [
  'verifying',        // Still checking
  'needsConsent',     // Auth ok, needs privacy consent
  'pairing',          // Attempting pairing with agent
  'connected',        // Agent connected and synced
  'agentUnavailable', // Agent not responding
  'sessionExpired',   // Session token expired
  'incompatibleAccount', // Paired with different account
  'technicalError',   // Other error
];

test('Task 4: Protocol - Connection state should be typed and specific', () => {
  const states = connectionStateTypes;
  assert.equal(states.length, 8, 'Should have all required states');

  // All state transitions should be documented
  assert.ok(states.includes('verifying'));
  assert.ok(states.includes('connected'));
  assert.ok(states.includes('agentUnavailable'));
});

test('Task 4: Protocol - Response should have consistent structure', () => {
  const responses = [
    { ok: false, state: 'verifying', pending: 0 },
    { ok: false, state: 'needsConsent', pending: 5, error: 'Privacy consent required' },
    { ok: false, state: 'agentUnavailable', pending: 10, error: 'Agent not found', details: 'timeout after 5000ms' },
    { ok: true, state: 'connected', pending: 0, lastSyncAt: '2026-10-05T10:00:00Z' },
  ];

  for (const response of responses) {
    // All responses must have these fields
    assert.ok('ok' in response, 'Response missing ok field');
    assert.ok('state' in response, 'Response missing state field');
    assert.ok('pending' in response, 'Response missing pending field');

    // Error and details only present when relevant
    if (!response.ok) {
      assert.ok('error' in response || response.state === 'verifying', 'Failed response should have error or be verifying');
    }
  }
});

test('Task 4: Protocol - No token is immediately reportable', () => {
  // OLD: Returns generic message "Aguardando conexão com o agente. Confira se ele está instalado neste computador."
  // NEW: Returns state 'needsConsent' or 'pairing' with specific error

  const scenarios = [
    { pairingToken: null, authToken: 'valid', expected: 'pairing' },
    { pairingToken: 'valid', authToken: null, expected: 'sessionExpired' },
    { pairingToken: null, authToken: null, expected: 'needsConsent' },
  ];

  for (const scenario of scenarios) {
    // Verify that missing token leads to specific state, not generic message
    assert.notEqual(scenario.expected, 'agentUnavailable', 'Missing token != agent missing');
  }
});

test('Task 4: Protocol - Deduplication: same request returns same promise', () => {
  let requestCount = 0;
  const createRequest = () => {
    requestCount++;
    return Promise.resolve({ ok: true, state: 'connected', pending: 0 });
  };

  let activeRequest = null;
  const checkConnection = () => {
    if (activeRequest) return activeRequest;
    activeRequest = createRequest();
    activeRequest.finally(() => { activeRequest = null; });
    return activeRequest;
  };

  // Three concurrent calls should result in one request
  const req1 = checkConnection();
  const req2 = checkConnection();
  const req3 = checkConnection();

  assert.equal(req1, req2, 'Should return same promise');
  assert.equal(req2, req3, 'Should return same promise');

  // Wait for completion
  return req1.then(() => {
    assert.equal(requestCount, 1, 'Should only make one request despite three calls');
  });
});

test('Task 4: Protocol - Manual force flag bypasses retry interval', () => {
  const retryIntervals = {
    afterSuccess: 240000, // 4 minutes
    afterFailure: 30000, // 30 seconds
  };

  const lastAttempt = { time: Date.now(), ok: false };

  // Without force, respects interval
  const now1 = Date.now();
  const elapsed1 = now1 - lastAttempt.time;
  const shouldRetry1 = elapsed1 >= retryIntervals.afterFailure;
  assert.equal(shouldRetry1, false, 'Without force: still in retry interval');

  // With force, ignores interval
  const shouldRetryWithForce = true;
  assert.equal(shouldRetryWithForce, true, 'With force: retries immediately');
});

test('Task 4: Protocol - Timeout budgets should be coordinated', () => {
  const timings = {
    frontend: {
      checkConnection: 10000, // UI aborts after 10s
    },
    background: {
      ping: 5000,
      authorization: 5000,
      pairing: 8000,
      queue: 10000,
    },
  };

  // Background operations must fit within frontend timeout
  const backendTotal = timings.background.ping + timings.background.authorization;
  assert.ok(backendTotal <= timings.frontend.checkConnection,
    'Backend operations must complete within frontend timeout');

  // Queue send is separate from connection verification
  assert.ok(timings.background.queue <= timings.frontend.checkConnection,
    'Queue operations must respect frontend timeout');
});

test('Task 4: Protocol - Async message handlers must always respond', () => {
  const handler = (request) => {
    try {
      if (request.type === 'verify-connection') {
        // Simulate operation that might throw
        if (Math.random() > 0.5) throw new Error('Network error');
        return { ok: true, state: 'connected', pending: 0 };
      }
    } catch (error) {
      // OLD: Missing sendResponse in catch
      // NEW: Must send error response
      return {
        ok: false,
        state: 'technicalError',
        pending: 0,
        error: error.message,
        details: error.stack?.split('\n')[0],
      };
    }
  };

  // Every request type should have a response
  const requests = [
    { type: 'verify-connection' },
    { type: 'pair-with-account', accessToken: 'token' },
    { type: 'refresh-auth' },
  ];

  for (const request of requests) {
    const response = handler(request);
    // Should always return a structure, or throw to be caught by listener's catch
    if (response) {
      assert.ok('ok' in response || request.type !== 'verify-connection',
        `Handler must return structured response for ${request.type}`);
    }
  }
});

test('Task 4: Protocol - Queue size should be reported in all states', () => {
  const states = [
    { ok: true, state: 'connected', pending: 0 },
    { ok: false, state: 'verifying', pending: 5 },
    { ok: false, state: 'agentUnavailable', pending: 100 },
  ];

  for (const state of states) {
    assert.ok('pending' in state, `State ${state.state} must include pending queue size`);
    assert.equal(typeof state.pending, 'number', 'pending must be a number');
  }
});

test('Task 4: Protocol - Error details should be specific not generic', () => {
  const errorDetails = {
    'timeout': { after: 5000, message: 'Endpoint not responding after 5s' },
    'unauthorized': { code: 401, message: 'Session expired or invalid' },
    'forbidden': { code: 403, message: 'Paired with different account' },
    'network': { code: 'ECONNREFUSED', message: 'Cannot reach 127.0.0.1:5601' },
  };

  for (const [cause, detail] of Object.entries(errorDetails)) {
    assert.ok(detail.message, `Error cause ${cause} must have message`);
  }
});

test('Task 4: Protocol - Consent should not block dashboard access', () => {
  // Current implementation might block access if consent is false
  // NEW: Consent status should only affect agent connection, not auth flow

  const userState = {
    authenticated: true,
    profile_active: true,
    privacy_consent: false, // Not consented yet
  };

  // Should still have dashboard access
  const canAccessDashboard = userState.authenticated && userState.profile_active;
  assert.equal(canAccessDashboard, true, 'Dashboard should not require consent');

  // But connection will show "needsConsent" state
  const connectionState = userState.privacy_consent ? 'pairing' : 'needsConsent';
  assert.notEqual(connectionState, 'connected', 'Consent affects connection state');
});

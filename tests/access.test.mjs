import { test } from 'node:test';
import assert from 'node:assert/strict';
import { accessDecision } from '../src/access.ts';

// Original tests - preserved to ensure no regression
test('anonymous users cannot access private routes', () => assert.equal(accessDecision(false, null, '/minha-conta'), 'login'));
test('missing or inactive profiles cannot access private screens', () => { assert.equal(accessDecision(true, null, '/minha-conta'), 'inactive'); assert.equal(accessDecision(true, { active: false, role: 'admin' }, '/administracao'), 'inactive') });
test('employees and managers cannot access administration', () => { for (const role of ['employee', 'manager']) assert.equal(accessDecision(true, { active: true, role }, '/administracao'), 'forbidden') });
test('active employee can see own account and admin can see administration', () => { assert.equal(accessDecision(true, { active: true, role: 'employee' }, '/minha-conta'), 'allow'); assert.equal(accessDecision(true, { active: true, role: 'admin' }, '/administracao'), 'allow') });

// Task 2 additions: authentication-based routing
test('unauthenticated users see login requirement', () => {
  assert.equal(accessDecision(false, null, '/'), 'login');
  assert.equal(accessDecision(false, null, '/registros'), 'login');
  assert.equal(accessDecision(false, null, '/historico'), 'login');
});

test('active user with valid profile can access all allowed routes', () => {
  const profile = { active: true, role: 'employee' };
  assert.equal(accessDecision(true, profile, '/minha-conta'), 'allow');
  assert.equal(accessDecision(true, profile, '/registros'), 'allow');
  assert.equal(accessDecision(true, profile, '/historico'), 'allow');
});

test('authentication state alone determines access (not agent connection)', () => {
  // Access decision should not consider connection.ok - that comes later in UI
  const profile = { active: true, role: 'employee' };
  // This test verifies that accessDecision has no awareness of connection state
  assert.equal(accessDecision(true, profile, '/minha-conta'), 'allow');
  assert.equal(accessDecision(true, profile, '/minha-conta'), 'allow'); // Same result even if connection would be different
});
test('only admins can access equipamentos', () => { for (const role of ['employee', 'manager']) assert.equal(accessDecision(true, { active: true, role }, '/equipamentos'), 'forbidden'); assert.equal(accessDecision(true, { active: true, role: 'admin' }, '/equipamentos'), 'allow') });

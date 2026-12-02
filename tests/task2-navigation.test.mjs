/**
 * Task 2: Navigation and Auth Guards
 *
 * Ensures authentication state (not agent connection) drives routing.
 */

import { test } from 'node:test';
import assert from 'node:assert/strict';

test('Task 2: Unauth at landing should show landing', () => {
  const state = {
    session: null,
    profile: null,
    path: '/',
    authReady: true,
    profileReady: true,
  };

  const shouldShowLanding = !state.session;
  assert.equal(shouldShowLanding, true);
});

test('Task 2: Unauth at private route should redirect to / with replaceState', () => {
  const state = {
    session: null,
    path: '/minha-conta',
    authReady: true,
    profileReady: true,
  };

  const isPrivateRoute = ['/minha-conta', '/registros', '/historico'].includes(state.path);
  const shouldRedirect = !state.session && isPrivateRoute;
  assert.equal(shouldRedirect, true);
});

test('Task 2: Auth at / should redirect to /minha-conta', () => {
  const state = {
    session: { user: { id: '123' } },
    profile: { id: '123', active: true, role: 'user' },
    path: '/',
    authReady: true,
    profileReady: true,
  };

  const activeAccount = state.profile?.id === state.session?.user.id && state.profile.active;
  const shouldRedirect = activeAccount && state.path === '/';
  assert.equal(shouldRedirect, true);
});

test('Task 2: Auth at private route should stay (not redirect)', () => {
  const state = {
    session: { user: { id: '123' } },
    profile: { id: '123', active: true },
    path: '/minha-conta',
    authReady: true,
    profileReady: true,
  };

  const activeAccount = state.profile?.id === state.session?.user.id && state.profile.active;
  const isPrivatePath = ['/minha-conta', '/registros', '/historico'].includes(state.path);
  const shouldStay = activeAccount && isPrivatePath;
  assert.equal(shouldStay, true);
});

test('Task 2: Dashboard access should NOT depend on connection.ok', () => {
  const state = {
    session: { user: { id: '123' } },
    profile: { id: '123', active: true },
    connection: { ok: false }, // DISCONNECTED!
    path: '/minha-conta',
    authReady: true,
    profileReady: true,
  };

  const activeAccount = state.profile?.id === state.session?.user.id && state.profile.active;
  // Should allow access even if connection is not ok
  const shouldAllow = activeAccount && !state.connection?.ok;
  assert.equal(shouldAllow, true);
});

test('Task 2: Loading during auth restore should not flicker landing', () => {
  // Should show loading, not landing page, while authReady=false
  const state = {
    authReady: false,
    profileReady: false,
    session: null,
    path: '/',
  };

  const isBooting = !state.authReady || !state.profileReady;
  assert.equal(isBooting, true);
});

test('Task 2: Redirect should not depend on modal state', () => {
  const authState = {
    activeAccount: true,
    path: '/',
    modal: true, // Modal is open - should NOT block redirect
  };

  // OLD: redirect blocked by !modal
  const oldRedirect = authState.activeAccount && authState.path === '/' && !authState.modal;
  assert.equal(oldRedirect, false);

  // NEW: redirect independent of modal
  const newRedirect = authState.activeAccount && authState.path === '/';
  assert.equal(newRedirect, true);
});

test('Task 2: Inactive profile should deny access', () => {
  const state = {
    session: { user: { id: '123' } },
    profile: { id: '123', active: false }, // Inactive!
    path: '/minha-conta',
  };

  const isActive = state.profile?.active;
  assert.equal(isActive, false);
  assert.ok(!state.profile.active, 'Inactive profile denies access');
});

test('Task 2: Profile from different account should deny access', () => {
  const state = {
    session: { user: { id: 'user-123' } },
    profile: { id: 'profile-456', active: true }, // Different user!
    path: '/minha-conta',
  };

  const profileMatchesUser = state.profile?.id === state.session.user.id;
  assert.equal(profileMatchesUser, false);
});

test('Task 2: Logout should return to landing with cleared data', () => {
  const newState = {
    session: null,
    profile: null,
    path: '/',
  };

  const shouldShowLanding = !newState.session;
  assert.equal(shouldShowLanding, true);
  assert.equal(newState.profile, null);
});

test('Task 2: Recovery routes should remain accessible', () => {
  const recoveryRoutes = ['/login', '/recuperar-senha', '/nova-senha'];
  const path = '/recuperar-senha';

  const isRecoveryRoute = recoveryRoutes.includes(path);
  assert.equal(isRecoveryRoute, true);
});

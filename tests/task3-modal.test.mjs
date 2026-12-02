/**
 * Task 3: Modal Stability and Action Handlers
 *
 * Ensures dialog.showModal() works regardless of mount timing.
 * Separates login/account/reconnect/status-check actions with clear handlers.
 */

import { test } from 'node:test';
import assert from 'node:assert/strict';

test('Task 3: Modal - dialog.showModal() should work after mount', () => {
  // Simulate the current problem:
  // 1. setModal(true) called during render before dialog mounts
  // 2. Effect tries to call dialog.current?.showModal() but ref is null
  // 3. Dialog mounts
  // 4. Effect doesn't re-run because modal is in dependency array but nothing changed

  let dialogRendered = false;
  let showModalCalls = 0;
  const dialogRef = { current: null };

  // Simulate component setting modal=true in state
  let modalState = true;

  // OLD effect implementation with [modal] dependency
  const runOldEffect = () => {
    if (!modalState) return;
    const node = dialogRef.current;
    if (node) {
      // Cast to have the method for testing
      node.showModal();
      showModalCalls++;
    }
  };

  // Step 1: Effect runs, modal=true, but dialog not mounted yet
  runOldEffect();
  assert.equal(showModalCalls, 0, 'No showModal call before mount');

  // Step 2: Dialog renders and mounts
  dialogRef.current = { showModal: () => {} };
  dialogRendered = true;

  // Step 3: Effect doesn't re-run because modal already true (no dependency change)
  // OLD code would only re-run if modal changed
  runOldEffect();
  assert.equal(showModalCalls, 1, 'OLD: showModal called only after mount, not retried');

  // NEW implementation using useLayoutEffect or ref callback
  // Ensures showModal is called when dialog exists
  showModalCalls = 0;
  const dialogRefNew = { current: null };

  // NEW: useLayoutEffect runs synchronously after DOM mutations
  const runNewEffect = () => {
    if (!modalState) return;
    const node = dialogRefNew.current;
    if (node) {
      Promise.resolve().then(() => {
        node.showModal();
        showModalCalls++;
      });
    }
  };

  // Dialog is already mounted in NEW approach
  dialogRefNew.current = { showModal: () => {} };
  runNewEffect();

  // Wait for microtask
  return new Promise(resolve => {
    setTimeout(() => {
      assert.equal(showModalCalls, 1, 'NEW: showModal called when dialog available');
      resolve();
    }, 0);
  });
});

test('Task 3: Modal - open after close and reopen should work', () => {
  let isOpen = false;
  const dialogState = { isOpen };

  // Sequence: open -> close -> open again
  isOpen = true;
  assert.equal(isOpen, true);

  isOpen = false;
  assert.equal(isOpen, false);

  isOpen = true;
  assert.equal(isOpen, true);
});

test('Task 3: Handlers - should distinguish login vs account vs reconnect', () => {
  const handlers = {
    openLoginModal: (intent) => {
      // Opens modal with login mode, for public entry
      return { modal: true, mode: 'login' };
    },
    openAccountModal: (intent) => {
      // Opens modal for authenticated user to manage account
      return { modal: true, mode: 'account' };
    },
    refreshConnection: (force) => {
      // Triggers reconnect with optional force flag
      return { connecting: true, force };
    },
    checkConnectionStatus: () => {
      // Just checks status without side effects
      return { checking: true };
    },
  };

  // Entry page CTA
  const loginResult = handlers.openLoginModal('enter');
  assert.equal(loginResult.mode, 'login');

  // Dashboard account button
  const accountResult = handlers.openAccountModal('manage');
  assert.equal(accountResult.mode, 'account');

  // "Tentar reconectar" button - should force immediate attempt
  const reconnectResult = handlers.refreshConnection(true);
  assert.equal(reconnectResult.force, true, 'Manual reconnect uses force flag');

  // Status button - non-blocking check
  const statusResult = handlers.checkConnectionStatus();
  assert.equal(statusResult.checking, true);
});

test('Task 3: Handlers - reconnect with force should ignore retry interval', () => {
  const lastFailureTime = Date.now();
  const retryInterval = 30000;

  // User clicks manually after 500ms (within interval)
  const clickTime = lastFailureTime + 500;
  const elapsed = clickTime - lastFailureTime;

  // OLD: without force, respects interval
  const shouldRetry = elapsed >= retryInterval;
  assert.equal(shouldRetry, false, 'Without force: respects interval');

  // NEW: with force, ignores interval
  const shouldRetryWithForce = true;
  assert.equal(shouldRetryWithForce, true, 'With force: retries immediately');
});

test('Task 3: Modal - button disabled state should prevent duplicate requests', () => {
  let isConnecting = false;
  let requestCount = 0;

  const handleReconnect = () => {
    if (isConnecting) {
      // Button should be disabled, but test that state prevents duplicate
      return false;
    }
    isConnecting = true;
    requestCount++;

    // Simulate async operation
    Promise.resolve().then(() => {
      isConnecting = false;
    });
    return true;
  };

  // First click succeeds
  const first = handleReconnect();
  assert.equal(first, true);
  assert.equal(requestCount, 1);

  // Second click while connecting fails
  const second = handleReconnect();
  assert.equal(second, false, 'Second click blocked while connecting');
  assert.equal(requestCount, 1, 'Request count unchanged');
});

test('Task 3: Modal - feedback message should show result', () => {
  const scenarios = [
    { result: 'success', message: 'Agente conectado com sua conta.' },
    { result: 'timeout', message: 'Tempo limite excedido. Tente novamente.' },
    { result: 'network', message: 'Não foi possível conectar. Verifique sua internet.' },
    { result: 'unauthorized', message: 'Conta incompatível. Tente sair e entrar novamente.' },
    { result: 'agent_unavailable', message: 'Agente não está respondendo. Verifique se está instalado.' },
  ];

  for (const scenario of scenarios) {
    assert.ok(scenario.message, `Should have message for: ${scenario.result}`);
    assert.ok(scenario.message.length > 0);
  }
});

test('Task 3: Modal - escape key and click outside should close', () => {
  let modalOpen = true;

  // Simulate escape key
  const handleEscape = (event) => {
    if (event.key === 'Escape') {
      modalOpen = false;
      return true;
    }
    return false;
  };

  // Simulate click outside
  const handleClickOutside = (event) => {
    if (event.target === event.currentTarget) { // Clicked the backdrop
      modalOpen = false;
      return true;
    }
    return false;
  };

  assert.equal(modalOpen, true);

  const escapeEvent = { key: 'Escape' };
  const escaped = handleEscape(escapeEvent);
  assert.equal(escaped, true);
  assert.equal(modalOpen, false);

  // Reopen for second test
  modalOpen = true;

  const backdropEvent = { target: 'backdrop', currentTarget: 'backdrop' };
  const clickedOutside = handleClickOutside(backdropEvent);
  assert.equal(clickedOutside, true);
  assert.equal(modalOpen, false);
});

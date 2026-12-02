import { test } from 'node:test';
import assert from 'node:assert/strict';
import { filtrarPerfis } from '../src/adminUsersFilter.ts';

const perfis = [
  { id: '1', full_name: 'Ana Souza', email: 'ana@x.com', role: 'employee', department_id: 'd1', department_name: 'Fiscal', active: true, created_at: '' },
  { id: '2', full_name: 'Bruno Lima', email: 'bruno@x.com', role: 'manager', department_id: 'd2', department_name: 'Contábil', active: true, created_at: '' },
  { id: '3', full_name: 'Carla Dias', email: 'carla@x.com', role: 'admin', department_id: 'd1', department_name: 'Fiscal', active: false, created_at: '' },
];

test('sem filtros retorna todos', () => {
  assert.equal(filtrarPerfis(perfis, '', '', '').length, 3);
});

test('busca por nome é case-insensitive e parcial', () => {
  assert.deepEqual(filtrarPerfis(perfis, 'ana', '', '').map(p => p.id), ['1']);
  assert.deepEqual(filtrarPerfis(perfis, 'SOUZA', '', '').map(p => p.id), ['1']);
});

test('filtro por papel', () => {
  assert.deepEqual(filtrarPerfis(perfis, '', 'manager', '').map(p => p.id), ['2']);
});

test('filtro por departamento', () => {
  assert.deepEqual(filtrarPerfis(perfis, '', '', 'd1').map(p => p.id).sort(), ['1', '3']);
});

test('busca, papel e departamento combinados', () => {
  assert.deepEqual(filtrarPerfis(perfis, 'carla', 'admin', 'd1').map(p => p.id), ['3']);
  assert.equal(filtrarPerfis(perfis, 'carla', 'manager', 'd1').length, 0);
});

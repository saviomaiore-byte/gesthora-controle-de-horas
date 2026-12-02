import {test} from 'node:test';
import assert from 'node:assert/strict';
import {csvCell} from '../src/csvCell.ts';

test('neutraliza fórmulas e preserva várias linhas numa célula', () => {
  assert.equal(csvCell('=HYPERLINK("x")'), '"\'=HYPERLINK(""x"")"');
  for (const c of ['+1', '-1', '@x', '\tx']) assert.equal(csvCell(c), "'" + c);
  assert.equal(csvCell('10 min\n- A'), '"10 min\n- A"');
  assert.equal(csvCell('normal'), 'normal');
});

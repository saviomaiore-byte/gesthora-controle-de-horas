import test from 'node:test';
import assert from 'node:assert/strict';
import {groupPassiveOverlaps,isReviewableOverlapGroup} from '../src/passiveReviewGroups.ts';

const period=(id,start,end,foreground,media='Aula no YouTube',seconds=20)=>({
 id,started_at:`2026-10-28T${start}-03:00`,ended_at:`2026-10-28T${end}-03:00`,
 seconds,foreground,media_title:media,media_kind:'video'
});

test('trechos contínuos do mesmo vídeo viram uma decisão apesar das trocas de janela',()=>{
 const rows=[
  period(2,'13:46:20','13:46:40','GestHora'),
  period(1,'13:46:00','13:46:20','Bloco de notas'),
  period(3,'13:46:42','13:47:02','GestHora')
 ];
 const groups=groupPassiveOverlaps(rows);
 assert.equal(groups.length,1);
 assert.deepEqual(groups[0].ids,[1,2,3]);
 assert.equal(groups[0].seconds,60);
 assert.deepEqual(groups[0].foregrounds,['Bloco de notas','GestHora']);
 assert.equal(groups[0].started_at,rows[1].started_at);
 assert.equal(groups[0].ended_at,rows[2].ended_at);
 assert.deepEqual(rows.map(row=>row.id),[2,1,3]);
});

test('pausa longa ou outro vídeo inicia nova decisão no agente anterior',()=>{
 const groups=groupPassiveOverlaps([
  period(1,'13:46:00','13:46:20','Editor'),
  period(2,'13:52:00','13:52:20','Editor'),
  period(3,'13:52:20','13:52:40','Editor','Outro vídeo')
 ]);
 assert.deepEqual(groups.map(group=>group.ids),[[1],[2],[3]]);
});

test('uma sessão de mídia junta fragmentos distantes e só aparece a partir de cinco minutos',()=>{
 const session='20000000-0000-4000-8000-000000000001';
 const rows=[
  {...period(1,'13:46:00','13:49:00','Editor','Aula',180),media_session:session},
  {...period(2,'14:05:00','14:07:00','Navegador','Aula renomeada',120),media_session:session}
 ];
 const groups=groupPassiveOverlaps(rows);
 assert.deepEqual(groups.map(group=>group.ids),[[1,2]]);
 assert.equal(isReviewableOverlapGroup(groups[0]),true);
 assert.equal(isReviewableOverlapGroup(groupPassiveOverlaps(rows.slice(0,1))[0]),false);
});

import { useEffect, useState } from 'react';
import type { SupabaseClient } from '@supabase/supabase-js';

type Progress = { xp: number; registered_days: number; reviewed_days: number; max_focus_seconds: number };
type Ranking = { rank_position: number; display_name: string; minutes: number; is_current: boolean; role?: string; demo?: boolean };
const demoRanking: Ranking[] = [
    { rank_position: 0, display_name: 'Marina Costa', minutes: 2520, is_current: false, role: 'Analista Fiscal · Nível 8', demo: true },
    { rank_position: 0, display_name: 'Diego Alves', minutes: 2385, is_current: false, role: 'Auditor Sênior · Nível 7', demo: true },
    { rank_position: 0, display_name: 'Carolina Mendes', minutes: 2250, is_current: false, role: 'Consultora Tributária · Nível 6', demo: true },
    { rank_position: 0, display_name: 'Rafael Lima', minutes: 2110, is_current: false, role: 'Analista Contábil · Nível 5', demo: true },
    { rank_position: 0, display_name: 'Juliana Rocha', minutes: 1965, is_current: false, role: 'Assistente Fiscal · Nível 4', demo: true },
];
const levels = [
    { xp: 0, name: 'Aprendiz das Horas' }, { xp: 120, name: 'Escrivão do Tempo' }, { xp: 300, name: 'Guardião dos Registros' },
    { xp: 600, name: 'Mestre das Horas' }, { xp: 1000, name: 'Contador-Escudeiro' }, { xp: 1500, name: 'Estagiário Lendário' },
    { xp: 2200, name: 'Auditor Sênior' }, { xp: 3200, name: 'Mestre do Registro' }, { xp: 4500, name: 'Conselheiro das Horas' }, { xp: 6000, name: 'Sócio Pleno' }
];
const time = (minutes: number) => `${Math.floor(minutes / 60)}h ${minutes % 60}min`;
export function levelFor(xp: number) { let index = 0; for (let i = 0; i < levels.length; i++)if (xp >= levels[i].xp) index = i; const current = levels[index], next = levels[Math.min(index + 1, levels.length - 1)]; return { number: index + 1, current, next, pct: current === next ? 100 : Math.round((xp - current.xp) / (next.xp - current.xp) * 100) } }
export function GuildProgress({ db }: { db: SupabaseClient }) {
    const [progress, setProgress] = useState<Progress>({ xp: 0, registered_days: 0, reviewed_days: 0, max_focus_seconds: 0 }), [ranking, setRanking] = useState<Ranking[]>([]), [view, setView] = useState<'mine' | 'all'>('mine');
    useEffect(() => { let live = true; Promise.all([db.rpc('get_guild_progress'), db.rpc('get_guild_ranking')]).then(([p, r]) => { if (!live) return; if (p.data) setProgress(p.data as Progress); if (r.data) setRanking(r.data as Ranking[]) }); return () => { live = false } }, [db]);
    const achievement = (icon: string, name: string, description: string, current: number, target: number, unit: string) => ({
        icon, name, description, unlocked: current >= target, progress: `${Math.min(current, target).toLocaleString('pt-BR')} / ${target.toLocaleString('pt-BR')} ${unit}`
    });
    const achievements = [
        achievement('✦', 'Primeiro Registro', 'Primeiro registro em apontamento oficial.', progress.xp, 1, 'min'),
        achievement('📜', 'Certidão de Uma Hora', 'Somou uma hora em registros oficiais.', progress.xp, 60, 'min'),
        achievement('🛡️', 'Jornada Completa', 'Acumulou oito horas de trabalho registrado.', progress.xp, 480, 'min'),
        achievement('🏰', 'Semana de Ofício', 'Alcançou quarenta horas em apontamentos oficiais.', progress.xp, 2400, 'min'),
        achievement('💯', 'Centurião das Horas', 'Ultrapassou cem horas oficialmente registradas.', progress.xp, 6000, 'min'),
        achievement('👑', 'Lenda da Guilda', 'Construiu um legado de 250 horas registradas.', progress.xp, 15000, 'min'),
        achievement('🌱', 'Ritmo Inicial', 'Registrou atividades em três dias diferentes.', progress.registered_days, 3, 'dias'),
        achievement('⚔️', 'Guardião da Rotina', 'Registrou atividades em cinco dias diferentes.', progress.registered_days, 5, 'dias'),
        achievement('🔥', 'Dez Dias de Jornada', 'Manteve registros oficiais em dez dias diferentes.', progress.registered_days, 10, 'dias'),
        achievement('🗓️', 'Mês de Conquistas', 'Registrou atividades em trinta dias diferentes.', progress.registered_days, 30, 'dias'),
        achievement('🏅', 'Veterano do Registro', 'Chegou a cem dias com atividades registradas.', progress.registered_days, 100, 'dias'),
        achievement('✅', 'Primeiro Expediente', 'Concluiu a revisão integral de um dia.', progress.reviewed_days, 1, 'dia'),
        achievement('📚', 'Arquivo em Ordem', 'Concluiu a revisão integral de três dias.', progress.reviewed_days, 3, 'dias'),
        achievement('⚖️', 'Fiscal dos Registros', 'Finalizou a revisão de dez dias de trabalho.', progress.reviewed_days, 10, 'dias'),
        achievement('🗄️', 'Mestre do Arquivo', 'Finalizou a revisão integral de trinta dias.', progress.reviewed_days, 30, 'dias'),
        achievement('⏱️', 'Meia Hora de Foco', 'Trinta minutos no mesmo contexto.', progress.max_focus_seconds, 1800, 's'),
        achievement('🎯', 'Foco Inabalável', 'Acumulou uma hora no mesmo contexto.', progress.max_focus_seconds, 3600, 's'),
        achievement('⌛', 'Certidão de Foco', 'Acumulou duas horas no mesmo contexto.', progress.max_focus_seconds, 7200, 's'),
        achievement('💎', 'Imersão Profunda', 'Alcançou quatro horas no mesmo contexto.', progress.max_focus_seconds, 14400, 's')
    ]; const visible = view === 'mine' ? achievements.filter(item => item.unlocked) : achievements;
    const currentLevel = levelFor(progress.xp);
    const displayRanking = [...ranking, ...demoRanking]
        .sort((a, b) => Number(b.minutes) - Number(a.minutes))
        .map((row, index) => ({ ...row, rank_position: index + 1 }));
    return <>
        <section className="guild-section achievements-section"><div className="guild-section-title"><div><h2>Conquistas</h2><span>certidões e medalhas</span></div><div className="achievement-tabs"><button className={view === 'mine' ? 'active' : ''} onClick={() => setView('mine')}>Minhas conquistas</button><button className={view === 'all' ? 'active' : ''} onClick={() => setView('all')}>Todas ({achievements.length})</button></div></div><div className="achievement-grid">{visible.length ? visible.map(item => <article className={`achievement ${item.unlocked ? 'unlocked' : 'locked'}`} key={item.name}><span className="achievement-icon">{item.icon}</span><b>{item.name}</b><p>{item.description}</p><small>{item.unlocked ? 'Conquistada' : item.progress}</small></article>) : <p className="guild-empty">Sua primeira conquista aparecerá quando você registrar tempo oficialmente.</p>}</div></section>
        <section className="guild-section ranking-section"><div className="guild-section-title"><div><h2>Ranking da guilda</h2><span>ordem semanal por tempo registrado</span></div></div><div className="guild-board">{displayRanking.map(row => <div className={`guild-rank-row ${row.is_current ? 'me' : ''}`} key={row.rank_position + '-' + row.display_name}><span className="rank-pos">{row.rank_position}º</span><div><b>{row.is_current ? 'Você' : row.display_name}</b><span>{row.is_current ? `Nível ${currentLevel.number} · ${currentLevel.current.name}` : row.role || 'Membro da equipe'}</span></div><strong>{time(Number(row.minutes))}</strong></div>)}</div></section>
    </>;
}
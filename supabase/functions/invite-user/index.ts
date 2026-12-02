import { createClient } from 'npm:@supabase/supabase-js@2.116.0';

const CORS_HEADERS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};

const ROLES = ['employee', 'manager', 'admin'];

function json(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...CORS_HEADERS, 'Content-Type': 'application/json' },
  });
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: CORS_HEADERS });
  if (req.method !== 'POST') return json({ ok: false, error: 'Método não suportado' }, 405);

  try {
    const authHeader = req.headers.get('Authorization') ?? '';
    const jwt = authHeader.replace(/^Bearer\s+/i, '');
    if (!jwt) return json({ ok: false, error: 'Sessão ausente' }, 401);

    const supabaseUrl = Deno.env.get('SUPABASE_URL')!;
    const serviceRoleKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;
    const admin = createClient(supabaseUrl, serviceRoleKey);

    const { data: callerData, error: callerError } = await admin.auth.getUser(jwt);
    if (callerError || !callerData?.user) return json({ ok: false, error: 'Sessão inválida' }, 401);

    const { data: callerProfile, error: profileError } = await admin
      .from('profiles')
      .select('role, active, empresa_id')
      .eq('id', callerData.user.id)
      .single();
    if (profileError || !callerProfile || callerProfile.role !== 'admin' || !callerProfile.active) {
      return json({ ok: false, error: 'Apenas administradores podem convidar usuários' }, 403);
    }
    // Teste de invasão (19/11/2026): o convite aceitava qualquer empresa_id.
    // O convidado entra sempre na empresa do admin que convida.
    if (!callerProfile.empresa_id) {
      return json({ ok: false, error: 'Seu perfil não tem empresa definida' }, 403);
    }

    let body: { email?: string; full_name?: string; role?: string; department_id?: string | null; empresa_id?: string | null; redirect_to?: string };
    try {
      body = await req.json();
    } catch {
      return json({ ok: false, error: 'Corpo da requisição inválido' }, 400);
    }

    const email = (body.email ?? '').trim().toLowerCase();
    const fullName = (body.full_name ?? '').trim();
    const role = body.role ?? '';
    const departmentId = body.department_id || null;
    if (body.empresa_id && body.empresa_id !== callerProfile.empresa_id) {
      return json({ ok: false, error: 'Só é possível convidar para a sua própria empresa' }, 403);
    }
    const empresaId = callerProfile.empresa_id;
    const redirectTo = body.redirect_to || undefined;

    if (!email || !email.includes('@')) return json({ ok: false, error: 'E-mail inválido' }, 400);
    if (!fullName) return json({ ok: false, error: 'Nome inválido' }, 400);
    if (!ROLES.includes(role)) return json({ ok: false, error: 'Papel inválido' }, 400);

    const { data: invited, error: inviteError } = await admin.auth.admin.inviteUserByEmail(email, {
      data: { nome: fullName },
      redirectTo: redirectTo || undefined,
    });
    if (inviteError || !invited?.user) {
      return json({ ok: false, error: inviteError?.message ?? 'Não foi possível convidar' }, 400);
    }

    const { error: updateError } = await admin
      .from('profiles')
      .update({ full_name: fullName, role, department_id: departmentId, empresa_id: empresaId })
      .eq('id', invited.user.id);
    if (updateError) {
      return json({ ok: false, error: `Convite criado, mas papel não foi aplicado: ${updateError.message}` }, 500);
    }

    return json({ ok: true });
  } catch (e) {
    return json({ ok: false, error: 'Erro inesperado' }, 500);
  }
});

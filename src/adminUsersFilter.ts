export type Role = 'employee' | 'manager' | 'admin';

export type AdminProfile = {
  id: string;
  full_name: string;
  email: string;
  role: Role;
  department_id: string | null;
  department_name: string | null;
  empresa_id: string | null;
  empresa_name: string | null;
  active: boolean;
  created_at: string;
};

export function filtrarPerfis(
  perfis: AdminProfile[],
  busca: string,
  papel: string,
  departamentoId: string,
): AdminProfile[] {
  const termo = busca.trim().toLowerCase();
  return perfis.filter(p =>
    (!termo || p.full_name.toLowerCase().includes(termo)) &&
    (!papel || p.role === papel) &&
    (!departamentoId || p.department_id === departamentoId)
  );
}

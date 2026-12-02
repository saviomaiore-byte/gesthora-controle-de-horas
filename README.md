<div align="center">

# ⏱️ GestHora

**Controle de horas que se preenche sozinho: um agente registra onde o tempo foi, e a pessoa só revisa e confirma.**

![React](https://img.shields.io/badge/React-61DAFB?logo=react&logoColor=black)
![TypeScript](https://img.shields.io/badge/TypeScript-3178C6?logo=typescript&logoColor=white)
![Vite](https://img.shields.io/badge/Vite-646CFF?logo=vite&logoColor=white)
![Supabase](https://img.shields.io/badge/Supabase-3FCF8E?logo=supabase&logoColor=white)
![PostgreSQL](https://img.shields.io/badge/PostgreSQL-4169E1?logo=postgresql&logoColor=white)
![Python](https://img.shields.io/badge/agente-Python-3776AB?logo=python&logoColor=white)
![Extensão](https://img.shields.io/badge/extensão-Edge%20%7C%20Chrome-0078D7?logo=microsoftedge&logoColor=white)

<img src="docs/prints/1-inicio.png" alt="Tela inicial do GestHora" width="820">

</div>

---

## 💡 O problema

Apontar horas à mão é chato, e por isso fica para o fim do dia ou da semana, quando ninguém lembra mais em que trabalhou. O resultado são horas que não batem e relatórios em que ninguém confia.

## ✅ A solução

O GestHora tem três partes que trabalham juntas:

- 🖥️ **Agente no Windows:** registra os aplicativos e janelas em uso e o tempo ativo, só com autorização da pessoa.
- 🧩 **Extensão do navegador:** acrescenta o domínio e a aba ativa, para separar, por exemplo, "Portal da Receita" de "navegação".
- 🌐 **App web:** a pessoa revisa o que foi detectado, liga cada trecho a um **cliente e projeto** e confirma. Gestores acompanham a equipe e aprovam os registros.

## 📸 Telas

| Início: o dia em um anel | Registros confirmados |
|:---:|:---:|
| <img src="docs/prints/1-inicio.png" width="420"> | <img src="docs/prints/2-registros.png" width="420"> |
| **Relatório do dia** | **Meu perfil** |
| <img src="docs/prints/3-relatorios.png" width="420"> | <img src="docs/prints/5-perfil.png" width="420"> |

<details>
<summary>Mais telas: login e celular</summary>
<br>
<img src="docs/prints/0-login.png" width="420"> &nbsp; <img src="docs/prints/6-celular.png" width="260">
</details>

> As telas foram geradas com **dados fictícios** (pessoas, clientes e projetos inventados) e um usuário de demonstração.

## ✨ Funcionalidades

- **Anel do dia:** tempo ativo, ociosidade e início do expediente em uma visão só.
- **Revisão do que o agente detectou:** cada aplicativo ou contexto vira uma sugestão que a pessoa confirma, divide ou descarta.
- **Cronômetro e registro manual,** com cliente, projeto e descrição.
- **Fluxo de aprovação:** rascunho → enviado → aprovado ou rejeitado com motivo.
- **Relatórios:** detectado × registrado, tempo fora de atividade e resumo do período.
- **Equipe e administração:** papéis (funcionário, gestor, admin), departamentos, convites por e-mail e equipamentos.
- **Privacidade por padrão:** a coleta só começa com consentimento explícito, e a pessoa pode pausar a qualquer momento. Detalhes em [PRIVACY.md](PRIVACY.md).

## 🏗️ Arquitetura

```
Agente Windows (Python) ─┐
                          ├──▶ Supabase (PostgreSQL + RLS + Edge Functions) ◀── App web (React + TS)
Extensão do navegador ───┘                                                     (o mesmo código gera
                                                                                 a extensão)
```

- **Banco:** PostgreSQL no Supabase, com mais de 100 migrações versionadas em `supabase/migrations`. **Row Level Security** garante que cada pessoa só veja os próprios dados e que gestores vejam só a sua equipe.
- **Regras no banco:** funções SQL (RPC) para as operações sensíveis, como finalizar o cronômetro, dividir atividade e aprovar ou devolver registros. Assim a regra vale para todos os clientes (web, extensão e agente).
- **Agente:** Python, com testes automatizados para cada coletor (`connector/test_*.py`).
- **Edge Function** `invite-user` para convites de administração.
- **Segurança no CI:** varredura de segredos com Gitleaks (`.github/workflows/security.yml`).

## ▶️ Como rodar

```powershell
npm install
copy .env.example .env    # preencha VITE_SUPABASE_URL e VITE_SUPABASE_PUBLISHABLE_KEY do seu projeto
npm run dev
```

| Comando | O que faz |
|---|---|
| `npm run dev` | App web em modo desenvolvimento |
| `npm test` | Testes |
| `npm run build` | Build de produção |
| `npm run build:extension` | Gera o pacote da extensão em `connector/browser-extension` |

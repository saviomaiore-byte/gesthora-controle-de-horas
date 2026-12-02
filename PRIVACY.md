# Privacidade — GestHora

Atualizado em 25/11/2026.

## Base da coleta

Segundo a empresa, a equipe foi informada e assinou contrato autorizando a captura de atividade. Além disso, cada pessoa autoriza a coleta no próprio sistema: sem esse aceite, a extensão não cria nem envia eventos de navegação. Quando a coleta muda, como no número do chat do Komunic, o aceite é pedido de novo. Este documento descreve o que o sistema faz e não substitui o contrato.

## O que é coletado

**Extensão (navegador):** domínio, caminho da página ativa (por exemplo, `/contacts`), título da aba, navegador, horário, tipo de evento e se há reunião ou mídia em andamento. Os parâmetros (depois do `?`) e os fragmentos (depois do `#`) são descartados, com uma exceção: no Komunic (`app.komunic.net/newchat`), o número do chat é guardado para medir o tempo por chat; nome, telefone e mensagens não são lidos. Esse número pode identificar a conversa dentro do Komunic. No Google Meet, o caminho também é descartado.

**Agente do Windows:** períodos ativos, aplicativo e título da janela. O tempo conta enquanto houve uso de mouse ou teclado nos últimos 3 minutos; o agente não sabe quais teclas foram usadas. Para a descrição automática, usa também assunto de commits e nomes de arquivos alterados ou abertos, sem os caminhos das pastas.

Títulos, caminhos e nomes de arquivos podem conter informações de clientes ou identificar um documento ou atendimento.

## O que não é coletado

Texto digitado, teclas, senhas, capturas de tela, conteúdo de páginas, formulários ou mensagens, áudio e vídeo.

## Para que serve

Os totais são sugestões: a pessoa revisa e confirma o que vira registro de horas. O termômetro de produtividade classifica programas e sites; a nota e as escolhas de classificação são visíveis só para a própria pessoa.

## Quem vê

Cada pessoa vê a própria atividade detalhada. Gestores e administradores veem, pela tela Equipe, os registros e as atividades pendentes das pessoas a que têm acesso. O banco aplica essas restrições.

## Onde fica e por quanto tempo

- **Extensão:** até 3.000 eventos pendentes no navegador.
- **Computador:** `%LOCALAPPDATA%\HourCounterUnified` guarda sessão, fila, estado e eventos. Tokens e títulos são protegidos pelo Windows (DPAPI). Eventos detalhados do navegador ficam por 30 dias.
- **Servidor (Supabase):** totais, trechos de atividade, caminhos de páginas e registros. Rascunhos de descrição automática ficam por 30 dias. O prazo das demais categorias ainda precisa ser definido.

A senha é processada pelo serviço de autenticação; o aplicativo e o agente não a armazenam.

## Como interromper

Para o navegador, desative a extensão. Para o agente, use Pausar agente em Configurações ou desinstale o GestHora para Windows. Desativar um não desativa o outro. Para acesso, correção ou exclusão de dados, procure o responsável pelo GestHora na Empresa.

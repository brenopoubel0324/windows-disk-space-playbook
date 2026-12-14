# DiskMargin · Plano de ação para Windows

O DiskMargin deve ajudar a decidir se cabe uma tarefa no disco, investigar uma
queda de espaço livre e indicar a próxima ação segura. Quem só quer saber se
pode iniciar um build deve conseguir a resposta sem configurar o monitor.

**Escopo de planejamento · 14/12/2026.** A referência é a candidata
[0.1.4](https://github.com/brenopoubel0324/windows-disk-space-playbook/commit/4de0fcd747f14cd566f6975534abebc0b9d1f840).
Consulte o [guia do painel](../diskmargin/README.md) para usar a versão existente
e o [playbook](../README.md) para operar o monitor e os executores. As etapas
abaixo descrevem trabalho futuro. O plano não autoriza exclusões.

## Ponto de partida

| Componente | O que já faz | O que falta demonstrar |
| --- | --- | --- |
| Painel | Lê volumes fixos e o histórico disponível, simula espaço e consulta candidatos Quick Boot. Fecha ao sair. | A pessoa consegue distinguir uma leitura atual de um registro antigo e escolher uma ação segura? |
| Monitor | Registra espaço livre, medições por área, quedas, adiamentos e resultados de manutenção. | Quando falta uma comparação, é possível identificar o intervalo e a informação ausente? |
| Executores | Verificam margem e concorrência, isolam saídas e preservam evidências antes do descarte. | Após uma falha, é possível distinguir o resultado do teste, o material preservado e a limpeza pendente? |

Manter a interface sob demanda, sem serviço adicional, telemetria ou elevação
automática. Abrir e atualizar o painel deve continuar sem PowerShell nem varredura
de diretórios. As consultas explícitas mantêm a verificação de integridade dos
scripts. O monitor continua independente e a limpeza fica nos executores e nas
políticas previamente autorizadas.

## Primeiro caso a resolver

**Exemplo sintético.** Um volume cai de 44 para 36 GiB. O monitor encontra zero
candidatos e não consegue comparar duas áreas. Uma rodada prevê pico de 8 GiB
e precisa deixar 30 GiB livres.

1. Mostrar a queda de 8 GiB, o volume e os horários das duas leituras. Identificar
   as áreas sem comparação. A origem permanece indeterminada.
2. Explicar que a busca não encontrou candidatos nas áreas verificadas. Separar
   esse resultado de uma consulta vencida, incompleta, adiada ou nunca executada.
3. Mostrar que faltam 2 GiB para essa rodada. Oferecer nova leitura, investigação
   das áreas ausentes ou avaliação de um ambiente hospedado.
4. Se houver uma intervenção autorizada, medir novamente. Só liberar a rodada
   após a conferência dos executores em todos os volumes envolvidos.

O primeiro incremento termina quando esse caso for reproduzível com dados
sintéticos, inclusive ao perder e recuperar o registro durante uma atualização.
Não é necessário ampliar permissões ou criar novas regras de exclusão para isso.

## Experiência de uso

Manter as três abas. Exibir a conclusão e a ação disponível antes dos detalhes.

- **Visão geral.** Mostrar espaço livre, volume, hora da leitura e variação.
  Distinguir a consulta direta do Windows dos dados do monitor. Se os volumes
  divergirem, identificar o volume do histórico junto ao gráfico.
- **Simular build.** Pedir pastas, margem e pico. Exibir o volume limitante e a
  folga ou o déficit por volume. Preservar os campos ao trocar de aba. Uma
  simulação não reserva espaço e pode perder validade enquanto a janela está aberta.
- **Diagnóstico.** Começar pela última queda, com data, variação e cobertura da
  comparação. Se a análise detalhada for de outro intervalo, mostrar as duas
  datas. Separar o que cresceu, o que pode ser examinado e o que está protegido.
  Manter os detalhes do ReTrim em segundo plano na hierarquia visual.

Usar linguagem direta, navegação por teclado, foco visível e sinais que não
dependam só da cor. Verificar temas claro e escuro e escalas de 100%, 125% e
150%. Evitar assistente inicial, gráficos redundantes e avisos repetidos.

## Ordem de execução

### 1. Diagnosticar a queda · prioridade alta

Começar com os dados que o [leitor do monitor](../diskmargin/Core/Monitor.cs)
já recebe. Comparar medições válidas da mesma área, volume e intervalo. Ordenar
os crescimentos observados e indicar falhas de acesso, áreas sem referência e
horários vencidos. Não atribuir causalidade por coincidência de horário.

O histórico de tamanhos lógicos não explica sozinho o espaço físico ocupado.
Evitar somar diretórios sobrepostos ou deduzir ganho de arquivos com hard links.
Quando necessário, orientar uma [medição de bytes alocados](../README.md#medir-antes-e-depois-da-limpeza)
com WizTree ou equivalente. Guardar o CSV em outro volume ou reter só o resumo.

**Aceite.** Cobrir queda conhecida, origem indeterminada, troca de volume,
registro ausente, parcial, futuro e incompatível. Nenhum desses estados pode
virar zero por omissão. Manter a leitura do esquema 2. Se faltar um campo,
testar primeiro a compatibilidade entre monitor e painel antigo e novo.

### 2. Prevenir falta de espaço · prioridade alta

Calcular a folga após a rodada em bytes para cada volume.

~~~text
folga = espaço livre − pico previsto − margem desejada
~~~

Contar cada volume uma vez. Incluir o Windows, as pastas de trabalho e os
temporários. Explicar quando o painel inclui TMP em um volume adicional ao
avaliado pelo executor. Uma pasta inacessível deixa a decisão inconclusiva.
Com folga zero, a margem é atendida no limite. O executor repete a medição e
confere a reserva antes de iniciar.

**Aceite.** Testar o limite exato, um byte abaixo, volumes distintos, caminhos
duplicados e uma segunda rodada concorrente. Se o histórico for suficiente,
avaliar tendências como aviso separado. Só adotar previsão de esgotamento após
comparar previsões com resultados posteriores e contar alarmes falsos.

### 3. Qualificar candidatos · prioridade alta

Classificar cada item como protegido, pendente de conferência ou elegível por
regra explícita. Exibir o motivo, a data da busca e a estimativa apenas quando
disponível. Priorizar evitar a geração de duplicatas e usar retenção nativa.
Avaliar qualquer categoria nova primeiro em simulação.

**Aceite.** Proteger APKs, relatórios, logs úteis, código, mudanças locais,
perfis persistentes, estados de licença e rollback, SDKs e caches compartilhados.
Recusar descarte quando houver arquivo em uso, redirecionamento de caminho,
propriedade incerta, marcador pendente ou recuperação não comprovada.
O painel permanece sem botão de exclusão.

### 4. Encerrar rodadas com segurança · prioridade alta

Revisar os fluxos de [Gradle](../scripts/Executar-TesteGradle.ps1),
[emulador descartável](../scripts/Executar-TesteEmulador.ps1) e
[perfil persistente](../scripts/Executar-TestePersistente.ps1). Reutilizar o
registro de execução existente. No sucesso e na falha, confirmar a leitura das
evidências fora da área descartável antes de limpar os intermediários próprios.
Se a preservação falhar, manter as saídas. Após interrupção, retomar pelo
registro e conferir a identidade da rodada antes de repetir qualquer operação.

**Aceite.** Simular sucesso, falha do teste, falha de cópia, arquivo bloqueado e
interrupção. Preservar o código de erro original. No Gradle, classificar sucesso
com limpeza pendente somente quando `Execucao.json` indicar `Gradle = 0` e
`Limpeza.ItensPendentes > 0`. O código 2 isolado é ambíguo. Confirmar que uma
segunda tentativa não altera evidências nem arquivos de outra execução.

### 5. Validar a interface · prioridade normal

Observar uma pessoa tentando localizar a queda, explicar a falta de candidatos,
simular um build e identificar o próximo passo sem instruções. Registrar
hesitações, erros e a conclusão obtida. Se a pessoa interpretar uma estimativa
como espaço recuperado, revisar o texto antes de acrescentar controles.

**Aceite.** Repetir as tarefas com monitor ausente, dados desatualizados e
scripts bloqueados. A capacidade do volume continua consultável. Testar o
primeiro acesso às abas secundárias, a volta à simulação e a atualização do
diagnóstico após a perda e a recuperação do registro.

Se a navegação dificultar a tarefa, comparar a leitura de uma mesma árvore
sintética no WizTree, TreeSize e SpaceSniffer. Para avaliar como explicar o
alcance de uma limpeza, observar o BleachBit e o Sensor de Armazenamento do
Windows. Medir se a pessoa identifica a pasta, o risco e a próxima ação com
menos erros. Manter a solução mais simples quando o resultado for equivalente.

### 6. Medir desempenho e estabilidade · prioridade normal

Usar a [bancada Windows](../diskmargin/README.md#bancada-windows). A
[comparação hospedada da 0.1.4 com a 0.1.3](https://github.com/brenopoubel0324/windows-disk-space-playbook/actions/runs/49299260498)
é uma referência com dados sintéticos e cópias instrumentadas.

| Mediana no mesmo ambiente | 0.1.3 | 0.1.4 |
| --- | ---: | ---: |
| Primeira resposta da janela | 562,5 ms | 545 ms |
| Sinal de gráfico pronto | 602 ms | 577,5 ms |
| Memória privada | 30,11 MiB | 29,40 MiB |
| Memória residente total | 94,40 MiB | 93,02 MiB |

O sinal de prontidão não mede a apresentação física do quadro. A candidata
respondeu a 60 verificações em cinco minutos. A diferença entre medianas em uma
execução não comprova economia duradoura. Medir também o custo transferido para
a primeira abertura de cada aba e o consumo do monitor separado do painel.

**Aceite.** Repetir a comparação se um aumento superar 15% e atingir pelo menos
100 ms ou 5 MiB na métrica correspondente. Investigar travamento, saída anormal,
perda do histórico ou crescimento persistente de memória. Confirmar que fechar
o painel encerra o processo e que o monitor agendado continua sem janela visível.

### 7. Preparar a distribuição · após validar os fluxos essenciais

Em Windows x64 limpo, seguir o guia com uma conta comum e o .NET Desktop
Runtime 10. Conferir o ZIP portátil, a pasta de scripts e os hashes. Abrir sem
monitor, depois com registro compatível. Verificar que um script divergente
bloqueia a consulta correspondente sem impedir a leitura básica do volume.

**Aceite.** Registrar versão, revisão, SHA-256, ambiente, resultados e limitações.
Atualizar o guia junto de cada mudança visível. Manter o pacote anterior completo
para retorno, sem misturar versões dos scripts. Confirmar que trocar ou remover
o painel deixa registros, tarefas do monitor e ReTrim intactos. Publicação de
versão e integração na branch principal são decisões separadas.

## Como verificar cada entrega

- **Em desenvolvimento**, executar os [testes do núcleo e de contratos](../diskmargin/README.md#compilar-e-validar)
  e os testes do playbook afetados. Usar dados sintéticos e conferir o diff.
- **No Windows hospedado**, reservar a interface, as capturas e as aberturas
  repetidas para o [fluxo do DiskMargin](../.github/workflows/diskmargin.yml).
  Reaproveitar resultados da revisão correta dentro da franquia disponível.
- **Na máquina física**, combinar uma janela de teste. Comparar o painel com
  [Verificar-Espaco.ps1](../scripts/Verificar-Espaco.ps1) no mesmo instante.
  Medir a diferença de `LivreBytes` antes e depois e conferir novamente após
  outra rodada. Separar estimativa, variação do volume e ganho que persistiu.
  ReTrim confirmado não representa espaço liberado.
- **Se faltar margem**, avaliar uma rodada hospedada equivalente, com imagem,
  aceleração, retenção, armazenamento e tempo de execução disponíveis. Preservar
  recursos locais até comprovar que o cenário pode ser reproduzido.

## Limites do produto

O painel não executa builds, não altera políticas do Windows e não instala
tarefas. Ficam fora da limpeza automática arquivos pessoais, Lixeira, drivers,
componentes do Windows, dados de recuperação, hibernação e paginação.
Não publicar caminhos pessoais, inventários, configurações locais ou logs reais.
Ao retomar o trabalho, começar pelo caso sintético e registrar a evidência
da etapa concluída antes de ampliar a automação.

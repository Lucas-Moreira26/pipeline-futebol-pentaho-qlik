# Pipeline de dados de futebol: da fonte pública ao painel no Qlik Sense

Estudo de caso de ponta a ponta com ferramentas de mercado: extração de uma fonte web pública,
ETL no **Pentaho Data Integration**, **data warehouse em modelo estrela** no SQL Server e painel no
**Qlik Sense Desktop**.

Dados: [openfootball](https://github.com/openfootball) (JSON dos jogos e texto com os autores dos gols),
públicos e sem chave de acesso. Recorte do painel: **La Liga 2025-26**, com 380 jogos e 1.024 gols com autor identificado.

![Arquitetura](docs/img/arquitetura.png)

## O que o projeto mostra

- **Extração via HTTP** com validação do retorno e um parser em JavaScript, dentro do Pentaho, para um arquivo texto sem estrutura fixa.
- **Carga idempotente**: o mesmo job pode rodar várias vezes sem duplicar. As barreiras são o Unique rows, o Insert/Update pela chave natural, um MERGE e restrições UNIQUE no banco.
- **Qualidade de dados**:
  - registros rejeitados vão para CSV com o motivo;
  - a carga é interrompida se a fonte mudar de formato;
  - os nomes de times de fontes diferentes são casados automaticamente por "votação";
  - cada execução fica registrada em uma tabela de log.
- **Modelo estrela** com dimensões, fatos, staging e visões de análise (classificação, artilharia, gol a gol).
- **Modelo associativo no Qlik** sem chaves sintéticas, com 4 pastas: visão geral, classificação, tendências e artilharia. Os visuais combinam gráficos nativos e HTML.

## Estrutura

```
banco/            CREATE das tabelas, procedure de carga dos gols e visões (SQL Server)
pentaho/
  jobs/           job_carga_futebol.kjb, job_carga_gols.kjb
  transformacoes/ fut_01_staging, fut_02_dimensoes, fut_03_fato, fut_04_gols_staging
qlik/
  Estudo_Api.qvf  app do Qlik Sense Desktop
  script_carga.qvs  script de carga do app
docs/img/         imagens usadas neste README
```

## Fluxos no Pentaho

![job_carga_futebol](docs/img/pdi_job_carga_futebol.png)

![fut_01_staging](docs/img/pdi_fut_01_staging.png)

![fut_02_dimensoes](docs/img/pdi_fut_02_dimensoes.png)

![fut_03_fato](docs/img/pdi_fut_03_fato.png)

![job_carga_gols](docs/img/pdi_job_carga_gols.png)

![fut_04_gols_staging](docs/img/pdi_fut_04_gols_staging.png)

## Modelo no banco

![Modelo estrela](docs/img/modelo_banco.png)

## Painel no Qlik Sense

![Modelo associativo](docs/img/modelo_qlik.png)

![Visão geral](docs/img/pasta_1_visao_geral.jpg)

![Classificação](docs/img/pasta_2_classificacao.jpg)

![Tendências](docs/img/pasta_3_tendencias.jpg)

![Artilharia](docs/img/pasta_4_artilharia.jpg)

## Como reproduzir

1. **Banco:** no SQL Server (a edição Developer serve), crie um banco de estudo e rode `banco/01_modelo_futebol.sql` e depois `banco/02_gols.sql`.
2. **Pentaho (9.x):**
   - crie uma conexão de banco chamada `DWEstudo-Local` apontando para esse banco;
   - abra os jobs no Spoon e rode o `job_carga_futebol` com `LIGA=es.1` e `TEMPORADA=2025-26`;
   - depois rode o `job_carga_gols`, com `URL_TXT` apontando para o arquivo texto da mesma temporada no openfootball.
3. **Qlik Sense Desktop:**
   - copie `Estudo_Api.qvf` para a pasta de apps;
   - crie uma conexão OLE DB com o banco;
   - ajuste a variável `vConexao` no script e recarregue.
4. **Conferência:** números de referência da La Liga 2025-26: 380 jogos, 1.024 gols com autor, 22 viradas, Barcelona campeão com 94 pontos e Mbappé artilheiro com 25 gols.

Os rejeitados vão para `dados/rejeitados`, ao lado da pasta dos fluxos (parâmetro `PASTA_REJEITADOS`).

## Observações

Projeto de estudo pessoal, com dados públicos. Não usa dados nem conexões de nenhuma empresa.

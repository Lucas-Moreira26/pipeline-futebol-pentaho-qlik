/* =====================================================================
   DWEstudo - gols por jogador (artilharia), esquema fut
   Fonte: openfootball em texto (ex.: espana/2025-26/1-liga.txt)
   Carga: job /jobs/job_carga_gols (staging pelo Pentaho + fut.sp_carga_gols)
   ===================================================================== */
USE DWEstudo;
GO

IF OBJECT_ID('fut.stg_gol') IS NULL
CREATE TABLE fut.stg_gol (
    liga             varchar(10)   NOT NULL,
    temporada        varchar(10)   NOT NULL,
    numero_rodada    int           NULL,
    data_jogo        date          NULL,
    mandante_fonte   nvarchar(100) NOT NULL,
    visitante_fonte  nvarchar(100) NOT NULL,
    gols_mandante    int           NOT NULL,
    gols_visitante   int           NOT NULL,
    lado             char(1)       NOT NULL,      -- M = gol a favor do mandante, V = do visitante
    jogador          nvarchar(120) NOT NULL,
    minuto           int           NOT NULL,
    acrescimo        int           NOT NULL,
    tipo             char(1)       NOT NULL,      -- N = normal, P = pênalti, C = contra
    ordem            int           NOT NULL,      -- ordem do gol dentro do bloco do jogo
    dt_carga         datetime2(0)  NOT NULL CONSTRAINT df_stg_gol_dt DEFAULT SYSDATETIME()
);
GO

-- De-para dos nomes de time de cada fonte para a dim_time (gerado pelos próprios jogos)
IF OBJECT_ID('fut.de_para_time') IS NULL
CREATE TABLE fut.de_para_time (
    fonte        varchar(30)   NOT NULL,
    nome_fonte   nvarchar(100) NOT NULL,
    sk_time      int           NOT NULL REFERENCES fut.dim_time (sk_time),
    votos        int           NOT NULL,   -- em quantos jogos (rodada + placar) o par bateu
    dt_carga     datetime2(0)  NOT NULL CONSTRAINT df_de_para_dt DEFAULT SYSDATETIME(),
    CONSTRAINT pk_de_para_time PRIMARY KEY (fonte, nome_fonte)
);
GO

IF OBJECT_ID('fut.dim_jogador') IS NULL
CREATE TABLE fut.dim_jogador (
    sk_jogador   int IDENTITY(1,1) PRIMARY KEY,
    nome_jogador nvarchar(120) NOT NULL CONSTRAINT uq_dim_jogador UNIQUE,
    dt_carga     datetime2(0)  NOT NULL CONSTRAINT df_dim_jogador_dt DEFAULT SYSDATETIME()
);
GO

IF OBJECT_ID('fut.fato_gol') IS NULL
CREATE TABLE fut.fato_gol (
    sk_gol              bigint IDENTITY(1,1) PRIMARY KEY,
    sk_jogo             bigint NOT NULL REFERENCES fut.fato_jogo (sk_jogo),
    ordem_no_jogo       int    NOT NULL,
    sk_jogador          int    NOT NULL REFERENCES fut.dim_jogador (sk_jogador),
    sk_time_beneficiado int    NOT NULL REFERENCES fut.dim_time (sk_time),  -- time que ganhou o gol
    sk_time_jogador     int    NOT NULL REFERENCES fut.dim_time (sk_time),  -- time do jogador (difere no gol contra)
    lado                char(1) NOT NULL,
    minuto              int    NOT NULL,
    acrescimo           int    NOT NULL,
    tipo_gol            varchar(10) NOT NULL,          -- NORMAL, PENALTI, CONTRA
    minuto_ordenacao    AS (minuto * 100 + acrescimo) PERSISTED,
    periodo             AS (CASE WHEN minuto <= 45 THEN '1º tempo' ELSE '2º tempo' END) PERSISTED,
    dt_carga            datetime2(0) NOT NULL CONSTRAINT df_fato_gol_dt DEFAULT SYSDATETIME(),
    dt_atualizacao      datetime2(0) NULL,
    CONSTRAINT uq_fato_gol UNIQUE (sk_jogo, ordem_no_jogo),
    CONSTRAINT ck_fato_gol_tipo CHECK (tipo_gol IN ('NORMAL', 'PENALTI', 'CONTRA'))
);
GO

IF OBJECT_ID('fut.log_carga_gols') IS NULL
CREATE TABLE fut.log_carga_gols (
    id_carga          int IDENTITY(1,1) PRIMARY KEY,
    liga              varchar(10)  NOT NULL,
    temporada         varchar(10)  NOT NULL,
    dt_inicio         datetime2(0) NOT NULL DEFAULT SYSDATETIME(),
    dt_fim            datetime2(0) NULL,
    status            varchar(15)  NOT NULL,
    linhas_staging    int NULL,
    gols_inseridos    int NULL,
    gols_atualizados  int NULL,
    gols_removidos    int NULL,
    gols_total        int NULL,
    jogos_divergentes int NULL,     -- jogos cujo nº de gols na fato_gol difere do placar da fato_jogo
    mensagem          nvarchar(400) NULL
);
GO

/* ---------------------------------------------------------------------
   Carga: de-para de times -> dim_jogador -> fato_gol (MERGE) -> log
   Idempotente: rodar de novo não duplica; gol corrigido na fonte atualiza;
   gol que sumiu da fonte é removido (só nos jogos desta liga/temporada).
   --------------------------------------------------------------------- */
CREATE OR ALTER PROCEDURE fut.sp_carga_gols @liga varchar(10), @temporada varchar(10)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    DECLARE @fonte varchar(30) = 'openfootball-txt';
    DECLARE @sk_liga int = (SELECT sk_liga FROM fut.dim_liga WHERE cod_liga = @liga);
    DECLARE @sk_temp int = (SELECT sk_temporada FROM fut.dim_temporada WHERE cod_temporada = @temporada);
    DECLARE @id int, @msg nvarchar(400);

    INSERT INTO fut.log_carga_gols (liga, temporada, status, linhas_staging)
    VALUES (@liga, @temporada, 'EM ANDAMENTO', (SELECT COUNT(*) FROM fut.stg_gol));
    SET @id = SCOPE_IDENTITY();

    IF @sk_liga IS NULL OR @sk_temp IS NULL
       OR NOT EXISTS (SELECT 1 FROM fut.fato_jogo WHERE sk_liga = @sk_liga AND sk_temporada = @sk_temp)
    BEGIN
        SET @msg = N'Liga/temporada sem jogos na fato_jogo: rode antes o job_carga_futebol.';
        UPDATE fut.log_carga_gols SET status = 'ERRO', dt_fim = SYSDATETIME(), mensagem = @msg WHERE id_carga = @id;
        THROW 50001, @msg, 1;
    END;

    BEGIN TRAN;

    /* 1) De-para: cada nome da fonte vota no time da fato_jogo com mesma rodada e mesmo placar.
          O par verdadeiro aparece em quase todos os jogos do time; coincidências ficam com poucos votos. */
    ;WITH jt AS (SELECT DISTINCT numero_rodada, mandante_fonte, visitante_fonte, gols_mandante, gols_visitante
                   FROM fut.stg_gol),
          fj AS (SELECT numero_rodada, sk_time_mandante, sk_time_visitante, gols_mandante, gols_visitante
                   FROM fut.fato_jogo WHERE sk_liga = @sk_liga AND sk_temporada = @sk_temp AND situacao = 'REALIZADO'),
          pares AS (SELECT jt.mandante_fonte AS nome_fonte, fj.sk_time_mandante AS sk_time
                      FROM jt JOIN fj ON fj.numero_rodada = jt.numero_rodada
                                     AND fj.gols_mandante = jt.gols_mandante AND fj.gols_visitante = jt.gols_visitante
                    UNION ALL
                    SELECT jt.visitante_fonte, fj.sk_time_visitante
                      FROM jt JOIN fj ON fj.numero_rodada = jt.numero_rodada
                                     AND fj.gols_mandante = jt.gols_mandante AND fj.gols_visitante = jt.gols_visitante),
          votos AS (SELECT nome_fonte, sk_time, COUNT(*) AS n,
                           ROW_NUMBER() OVER (PARTITION BY nome_fonte ORDER BY COUNT(*) DESC) AS rk
                      FROM pares GROUP BY nome_fonte, sk_time)
    MERGE fut.de_para_time AS d
    USING (SELECT nome_fonte, sk_time, n FROM votos WHERE rk = 1) AS s
       ON d.fonte = @fonte AND d.nome_fonte = s.nome_fonte
    WHEN NOT MATCHED THEN INSERT (fonte, nome_fonte, sk_time, votos) VALUES (@fonte, s.nome_fonte, s.sk_time, s.n)
    WHEN MATCHED AND s.n > d.votos AND d.sk_time <> s.sk_time
         THEN UPDATE SET sk_time = s.sk_time, votos = s.n, dt_carga = SYSDATETIME();

    -- trava de qualidade: todo nome mapeado e nenhum time recebendo dois nomes da mesma liga/temporada
    IF EXISTS (SELECT 1 FROM (SELECT mandante_fonte AS n FROM fut.stg_gol UNION SELECT visitante_fonte FROM fut.stg_gol) x
                WHERE NOT EXISTS (SELECT 1 FROM fut.de_para_time d WHERE d.fonte = @fonte AND d.nome_fonte = x.n))
       OR EXISTS (SELECT d.sk_time FROM fut.de_para_time d
                   WHERE d.fonte = @fonte
                     AND d.nome_fonte IN (SELECT mandante_fonte FROM fut.stg_gol UNION SELECT visitante_fonte FROM fut.stg_gol)
                   GROUP BY d.sk_time HAVING COUNT(*) > 1)
    BEGIN
        ROLLBACK;
        SET @msg = N'De-para de times ambíguo ou incompleto: confira fut.de_para_time.';
        UPDATE fut.log_carga_gols SET status = 'ERRO', dt_fim = SYSDATETIME(), mensagem = @msg WHERE id_carga = @id;
        THROW 50002, @msg, 1;
    END;

    -- 2) Jogadores novos
    INSERT INTO fut.dim_jogador (nome_jogador)
    SELECT DISTINCT s.jogador FROM fut.stg_gol s
     WHERE NOT EXISTS (SELECT 1 FROM fut.dim_jogador j WHERE j.nome_jogador = s.jogador);

    -- 3) Fato: chave natural (jogo, ordem do gol no jogo)
    DECLARE @acoes TABLE (acao nvarchar(10));
    ;WITH alvo AS (SELECT g.* FROM fut.fato_gol g
                     JOIN fut.fato_jogo f ON f.sk_jogo = g.sk_jogo
                    WHERE f.sk_liga = @sk_liga AND f.sk_temporada = @sk_temp),
          origem AS (
            SELECT f.sk_jogo, s.ordem AS ordem_no_jogo, j.sk_jogador, s.lado, s.minuto, s.acrescimo,
                   CASE s.lado WHEN 'M' THEN f.sk_time_mandante ELSE f.sk_time_visitante END AS sk_time_beneficiado,
                   CASE WHEN (s.lado = 'M' AND s.tipo <> 'C') OR (s.lado = 'V' AND s.tipo = 'C')
                        THEN f.sk_time_mandante ELSE f.sk_time_visitante END AS sk_time_jogador,
                   CASE s.tipo WHEN 'P' THEN 'PENALTI' WHEN 'C' THEN 'CONTRA' ELSE 'NORMAL' END AS tipo_gol
              FROM fut.stg_gol s
              JOIN fut.de_para_time dm ON dm.fonte = @fonte AND dm.nome_fonte = s.mandante_fonte
              JOIN fut.de_para_time dv ON dv.fonte = @fonte AND dv.nome_fonte = s.visitante_fonte
              JOIN fut.fato_jogo f ON f.sk_liga = @sk_liga AND f.sk_temporada = @sk_temp
                                  AND f.sk_time_mandante = dm.sk_time AND f.sk_time_visitante = dv.sk_time
              JOIN fut.dim_jogador j ON j.nome_jogador = s.jogador)
    MERGE alvo AS t
    USING origem AS o ON t.sk_jogo = o.sk_jogo AND t.ordem_no_jogo = o.ordem_no_jogo
    WHEN MATCHED AND (t.sk_jogador <> o.sk_jogador OR t.minuto <> o.minuto OR t.acrescimo <> o.acrescimo
                      OR t.tipo_gol <> o.tipo_gol OR t.lado <> o.lado) THEN
        UPDATE SET sk_jogador = o.sk_jogador, minuto = o.minuto, acrescimo = o.acrescimo, tipo_gol = o.tipo_gol,
                   lado = o.lado, sk_time_beneficiado = o.sk_time_beneficiado, sk_time_jogador = o.sk_time_jogador,
                   dt_atualizacao = SYSDATETIME()
    WHEN NOT MATCHED BY TARGET THEN
        INSERT (sk_jogo, ordem_no_jogo, sk_jogador, sk_time_beneficiado, sk_time_jogador, lado, minuto, acrescimo, tipo_gol)
        VALUES (o.sk_jogo, o.ordem_no_jogo, o.sk_jogador, o.sk_time_beneficiado, o.sk_time_jogador, o.lado, o.minuto,
                o.acrescimo, o.tipo_gol)
    WHEN NOT MATCHED BY SOURCE THEN DELETE
    OUTPUT $action INTO @acoes;

    COMMIT;

    -- 4) Conferência e log
    UPDATE fut.log_carga_gols SET
           dt_fim            = SYSDATETIME(),
           status            = 'OK',
           gols_inseridos    = (SELECT COUNT(*) FROM @acoes WHERE acao = 'INSERT'),
           gols_atualizados  = (SELECT COUNT(*) FROM @acoes WHERE acao = 'UPDATE'),
           gols_removidos    = (SELECT COUNT(*) FROM @acoes WHERE acao = 'DELETE'),
           gols_total        = (SELECT COUNT(*) FROM fut.fato_gol g JOIN fut.fato_jogo f ON f.sk_jogo = g.sk_jogo
                                 WHERE f.sk_liga = @sk_liga AND f.sk_temporada = @sk_temp),
           jogos_divergentes = (SELECT COUNT(*) FROM fut.vw_conferencia_gols
                                 WHERE cod_liga = @liga AND cod_temporada = @temporada AND diferenca <> 0)
     WHERE id_carga = @id;
END;
GO

-- Jogos realizados em que o nº de gols por jogador não bate com o placar
CREATE OR ALTER VIEW fut.vw_conferencia_gols AS
SELECT l.cod_liga, t.cod_temporada, f.sk_jogo, f.numero_rodada, m.nome_time AS mandante, v.nome_time AS visitante,
       f.total_gols AS gols_placar, COUNT(g.sk_gol) AS gols_detalhados, f.total_gols - COUNT(g.sk_gol) AS diferenca
  FROM fut.fato_jogo f
  JOIN fut.dim_liga l ON l.sk_liga = f.sk_liga
  JOIN fut.dim_temporada t ON t.sk_temporada = f.sk_temporada
  JOIN fut.dim_time m ON m.sk_time = f.sk_time_mandante
  JOIN fut.dim_time v ON v.sk_time = f.sk_time_visitante
  LEFT JOIN fut.fato_gol g ON g.sk_jogo = f.sk_jogo
 WHERE f.situacao = 'REALIZADO'
 GROUP BY l.cod_liga, t.cod_temporada, f.sk_jogo, f.numero_rodada, m.nome_time, v.nome_time, f.total_gols;
GO

/* Detalhe de cada gol para o BI. gol_vitoria = 1 no gol que deixou o vencedor à frente em definitivo
   (o (n+1)-ésimo gol do vencedor em ordem cronológica, onde n = gols do perdedor). */
CREATE OR ALTER VIEW fut.vw_gol_detalhe AS
WITH g AS (
    SELECT g.*, f.gols_mandante, f.gols_visitante,
           ROW_NUMBER() OVER (PARTITION BY g.sk_jogo, g.lado ORDER BY g.minuto_ordenacao, g.ordem_no_jogo) AS n_lado,
           ROW_NUMBER() OVER (PARTITION BY g.sk_jogo ORDER BY g.minuto_ordenacao, g.ordem_no_jogo) AS n_jogo
      FROM fut.fato_gol g JOIN fut.fato_jogo f ON f.sk_jogo = g.sk_jogo)
SELECT g.sk_gol, g.sk_jogo, j.nome_jogador, tb.nome_time AS time_beneficiado, tj.nome_time AS time_jogador,
       g.lado, g.minuto, g.acrescimo, g.minuto_ordenacao, g.tipo_gol, g.periodo, g.n_jogo AS ordem_cronologica,
       CASE WHEN g.minuto <= 45 AND g.acrescimo = 0 THEN (g.minuto - 1) / 15 + 1     -- 1, 2, 3
            WHEN g.minuto <= 45                    THEN 4                           -- acréscimos do 1º tempo
            WHEN g.minuto <= 90 AND g.acrescimo = 0 THEN (g.minuto - 46) / 15 + 5   -- 5, 6, 7
            ELSE 8 END AS faixa_minuto,                                             -- acréscimos do 2º tempo
       CASE WHEN g.lado = 'M' AND g.gols_mandante > g.gols_visitante AND g.n_lado = g.gols_visitante + 1 THEN 1
            WHEN g.lado = 'V' AND g.gols_visitante > g.gols_mandante AND g.n_lado = g.gols_mandante + 1 THEN 1
            ELSE 0 END AS gol_vitoria,
       CASE WHEN g.n_jogo = 1 THEN 1 ELSE 0 END AS primeiro_gol
  FROM g
  JOIN fut.dim_jogador j ON j.sk_jogador = g.sk_jogador
  JOIN fut.dim_time tb ON tb.sk_time = g.sk_time_beneficiado
  JOIN fut.dim_time tj ON tj.sk_time = g.sk_time_jogador;
GO

CREATE OR ALTER VIEW fut.vw_artilharia AS
SELECT l.cod_liga, l.nome_liga, t.cod_temporada, j.nome_jogador, tm.nome_time,
       COUNT(*) AS gols,
       SUM(CASE WHEN g.tipo_gol = 'PENALTI' THEN 1 ELSE 0 END) AS gols_penalti,
       RANK() OVER (PARTITION BY l.cod_liga, t.cod_temporada ORDER BY COUNT(*) DESC) AS posicao
  FROM fut.fato_gol g
  JOIN fut.fato_jogo f ON f.sk_jogo = g.sk_jogo
  JOIN fut.dim_liga l ON l.sk_liga = f.sk_liga
  JOIN fut.dim_temporada t ON t.sk_temporada = f.sk_temporada
  JOIN fut.dim_jogador j ON j.sk_jogador = g.sk_jogador
  JOIN fut.dim_time tm ON tm.sk_time = g.sk_time_jogador
 WHERE g.tipo_gol <> 'CONTRA'
 GROUP BY l.cod_liga, l.nome_liga, t.cod_temporada, j.nome_jogador, tm.nome_time;
GO

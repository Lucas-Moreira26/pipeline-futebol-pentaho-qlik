/* =====================================================================
   DWEstudo - modelo estrela de futebol (fonte: openfootball)
   Esquema fut: staging -> dimensões -> fato, com log de carga.
   Pode ser executado de novo: só cria o que não existe.
   ===================================================================== */
USE DWEstudo;
GO
IF SCHEMA_ID('fut') IS NULL EXEC ('CREATE SCHEMA fut');
GO

/* ---------- staging: espelho do que veio da fonte (truncada a cada carga) */
IF OBJECT_ID('fut.stg_jogo') IS NULL
CREATE TABLE fut.stg_jogo (
    liga              varchar(10)  NOT NULL,
    temporada         varchar(10)  NOT NULL,
    rodada            varchar(40)  NOT NULL,
    numero_rodada     smallint     NULL,
    data_jogo         date         NOT NULL,
    hora              varchar(5)   NULL,
    mandante          varchar(80)  NOT NULL,
    visitante         varchar(80)  NOT NULL,
    gols_mandante     tinyint      NULL,
    gols_visitante    tinyint      NULL,
    gols_mandante_1t  tinyint      NULL,
    gols_visitante_1t tinyint      NULL,
    resultado         char(1)      NULL,
    situacao          varchar(10)  NOT NULL,
    dt_carga          datetime2(0) NOT NULL CONSTRAINT df_stg_jogo_dt DEFAULT SYSDATETIME()
);
GO

/* ---------- dimensão data (pré-carregada 2015-2035) */
IF OBJECT_ID('fut.dim_data') IS NULL
CREATE TABLE fut.dim_data (
    sk_data         int         NOT NULL CONSTRAINT pk_dim_data PRIMARY KEY,  -- AAAAMMDD
    data            date        NOT NULL,
    ano             smallint    NOT NULL,
    trimestre       tinyint     NOT NULL,
    mes             tinyint     NOT NULL,
    nome_mes        varchar(10) NOT NULL,
    dia             tinyint     NOT NULL,
    dia_semana      tinyint     NOT NULL,   -- 1 = domingo ... 7 = sábado
    nome_dia_semana varchar(10) NOT NULL,
    fim_de_semana   bit         NOT NULL
);
GO
IF NOT EXISTS (SELECT 1 FROM fut.dim_data)
BEGIN
    DECLARE @d date = '2015-01-01';
    WHILE @d <= '2035-12-31'
    BEGIN
        DECLARE @dw tinyint = (DATEDIFF(day, '19000107', @d) % 7) + 1;  -- independe de SET DATEFIRST
        INSERT fut.dim_data VALUES (
            CONVERT(int, CONVERT(char(8), @d, 112)), @d, YEAR(@d), DATEPART(quarter, @d), MONTH(@d),
            CHOOSE(MONTH(@d), 'janeiro','fevereiro','março','abril','maio','junho','julho','agosto',
                   'setembro','outubro','novembro','dezembro'),
            DAY(@d), @dw,
            CHOOSE(@dw, 'domingo','segunda','terça','quarta','quinta','sexta','sábado'),
            CASE WHEN @dw IN (1, 7) THEN 1 ELSE 0 END);
        SET @d = DATEADD(day, 1, @d);
    END
END
GO

/* ---------- dimensão liga (pré-cadastro das principais; códigos novos entram pela carga) */
IF OBJECT_ID('fut.dim_liga') IS NULL
CREATE TABLE fut.dim_liga (
    sk_liga   int IDENTITY(1,1) NOT NULL CONSTRAINT pk_dim_liga PRIMARY KEY,
    cod_liga  varchar(10)  NOT NULL CONSTRAINT uq_dim_liga UNIQUE,
    nome_liga varchar(60)  NOT NULL,
    pais      varchar(40)  NULL,
    divisao   tinyint      NULL,
    dt_carga  datetime2(0) NOT NULL CONSTRAINT df_dim_liga_dt DEFAULT SYSDATETIME()
);
GO
MERGE fut.dim_liga AS d
USING (VALUES
    ('en.1','Premier League','Inglaterra',1), ('en.2','Championship','Inglaterra',2),
    ('en.3','League One','Inglaterra',3),     ('en.4','League Two','Inglaterra',4),
    ('es.1','La Liga','Espanha',1),           ('es.2','La Liga 2','Espanha',2),
    ('de.1','Bundesliga','Alemanha',1),       ('de.2','2. Bundesliga','Alemanha',2),
    ('it.1','Serie A','Itália',1),            ('it.2','Serie B','Itália',2),
    ('fr.1','Ligue 1','França',1),            ('fr.2','Ligue 2','França',2),
    ('pt.1','Primeira Liga','Portugal',1),    ('nl.1','Eredivisie','Holanda',1),
    ('be.1','Pro League','Bélgica',1),        ('at.1','Bundesliga Austríaca','Áustria',1),
    ('at.2','2. Liga Austríaca','Áustria',2), ('sco.1','Premiership','Escócia',1),
    ('tr.1','Süper Lig','Turquia',1),         ('gr.1','Super League','Grécia',1)
) AS s (cod_liga, nome_liga, pais, divisao)
ON d.cod_liga = s.cod_liga
WHEN NOT MATCHED THEN INSERT (cod_liga, nome_liga, pais, divisao) VALUES (s.cod_liga, s.nome_liga, s.pais, s.divisao);
GO

/* ---------- dimensão temporada */
IF OBJECT_ID('fut.dim_temporada') IS NULL
CREATE TABLE fut.dim_temporada (
    sk_temporada  int IDENTITY(1,1) NOT NULL CONSTRAINT pk_dim_temporada PRIMARY KEY,
    cod_temporada varchar(10)  NOT NULL CONSTRAINT uq_dim_temporada UNIQUE,   -- ex.: 2026-27
    ano_inicio    smallint     NOT NULL,
    ano_fim       smallint     NOT NULL,
    dt_carga      datetime2(0) NOT NULL CONSTRAINT df_dim_temporada_dt DEFAULT SYSDATETIME()
);
GO

/* ---------- dimensão time */
IF OBJECT_ID('fut.dim_time') IS NULL
CREATE TABLE fut.dim_time (
    sk_time   int IDENTITY(1,1) NOT NULL CONSTRAINT pk_dim_time PRIMARY KEY,
    nome_time varchar(80)  NOT NULL CONSTRAINT uq_dim_time UNIQUE,
    dt_carga  datetime2(0) NOT NULL CONSTRAINT df_dim_time_dt DEFAULT SYSDATETIME()
);
GO

/* ---------- fato: um registro por jogo */
IF OBJECT_ID('fut.fato_jogo') IS NULL
CREATE TABLE fut.fato_jogo (
    sk_jogo           bigint IDENTITY(1,1) NOT NULL CONSTRAINT pk_fato_jogo PRIMARY KEY,
    sk_liga           int          NOT NULL CONSTRAINT fk_fato_liga REFERENCES fut.dim_liga (sk_liga),
    sk_temporada      int          NOT NULL CONSTRAINT fk_fato_temporada REFERENCES fut.dim_temporada (sk_temporada),
    sk_data           int          NOT NULL CONSTRAINT fk_fato_data REFERENCES fut.dim_data (sk_data),
    sk_time_mandante  int          NOT NULL CONSTRAINT fk_fato_mandante REFERENCES fut.dim_time (sk_time),
    sk_time_visitante int          NOT NULL CONSTRAINT fk_fato_visitante REFERENCES fut.dim_time (sk_time),
    rodada            varchar(40)  NOT NULL,
    numero_rodada     smallint     NULL,
    hora              varchar(5)   NULL,
    gols_mandante     tinyint      NULL,
    gols_visitante    tinyint      NULL,
    gols_mandante_1t  tinyint      NULL,
    gols_visitante_1t tinyint      NULL,
    resultado         char(1)      NULL,          -- M / E / V
    situacao          varchar(10)  NOT NULL,      -- REALIZADO / AGENDADO
    total_gols        AS (CONVERT(smallint, gols_mandante) + gols_visitante) PERSISTED,
    pontos_mandante   AS (CASE resultado WHEN 'M' THEN 3 WHEN 'E' THEN 1 WHEN 'V' THEN 0 END) PERSISTED,
    pontos_visitante  AS (CASE resultado WHEN 'V' THEN 3 WHEN 'E' THEN 1 WHEN 'M' THEN 0 END) PERSISTED,
    dt_carga          datetime2(0) NOT NULL CONSTRAINT df_fato_jogo_dt DEFAULT SYSDATETIME(),
    dt_atualizacao    datetime2(0) NULL,
    -- chave natural: impede o mesmo jogo duas vezes
    CONSTRAINT uq_fato_jogo UNIQUE (sk_liga, sk_temporada, rodada, sk_time_mandante, sk_time_visitante),
    CONSTRAINT ck_fato_times CHECK (sk_time_mandante <> sk_time_visitante)
);
GO
IF OBJECT_ID('fut.trg_fato_jogo_atualizacao') IS NULL
EXEC ('CREATE TRIGGER fut.trg_fato_jogo_atualizacao ON fut.fato_jogo AFTER UPDATE AS
BEGIN
    SET NOCOUNT ON;
    IF UPDATE(dt_atualizacao) RETURN;
    UPDATE f SET dt_atualizacao = SYSDATETIME()
      FROM fut.fato_jogo f JOIN inserted i ON i.sk_jogo = f.sk_jogo;
END');
GO

/* ---------- log de cada execução do job */
IF OBJECT_ID('fut.log_carga') IS NULL
CREATE TABLE fut.log_carga (
    id_carga          int IDENTITY(1,1) NOT NULL CONSTRAINT pk_log_carga PRIMARY KEY,
    liga              varchar(10)  NOT NULL,
    temporada         varchar(10)  NOT NULL,
    dt_inicio         datetime2(0) NOT NULL CONSTRAINT df_log_inicio DEFAULT SYSDATETIME(),
    dt_fim            datetime2(0) NULL,
    status            varchar(15)  NOT NULL,     -- EM ANDAMENTO / OK / ERRO
    linhas_staging    int NULL,
    jogos_inseridos   int NULL,
    jogos_atualizados int NULL,
    jogos_total       int NULL,
    jogos_realizados  int NULL
);
GO

/* ---------- visão de análise: classificação por liga/temporada */
CREATE OR ALTER VIEW fut.vw_classificacao AS
WITH partidas AS (
    SELECT sk_liga, sk_temporada, sk_time_mandante AS sk_time, gols_mandante AS gp, gols_visitante AS gc, pontos_mandante AS pts
      FROM fut.fato_jogo WHERE situacao = 'REALIZADO'
    UNION ALL
    SELECT sk_liga, sk_temporada, sk_time_visitante, gols_visitante, gols_mandante, pontos_visitante
      FROM fut.fato_jogo WHERE situacao = 'REALIZADO'
)
SELECT l.cod_liga, l.nome_liga, t.cod_temporada, tm.nome_time,
       COUNT(*) AS jogos, SUM(CASE WHEN p.pts = 3 THEN 1 ELSE 0 END) AS vitorias,
       SUM(CASE WHEN p.pts = 1 THEN 1 ELSE 0 END) AS empates, SUM(CASE WHEN p.pts = 0 THEN 1 ELSE 0 END) AS derrotas,
       SUM(p.gp) AS gols_pro, SUM(p.gc) AS gols_contra, SUM(p.gp) - SUM(p.gc) AS saldo, SUM(p.pts) AS pontos,
       RANK() OVER (PARTITION BY l.cod_liga, t.cod_temporada
                    ORDER BY SUM(p.pts) DESC, SUM(p.gp) - SUM(p.gc) DESC, SUM(p.gp) DESC) AS posicao
  FROM partidas p
  JOIN fut.dim_liga l ON l.sk_liga = p.sk_liga
  JOIN fut.dim_temporada t ON t.sk_temporada = p.sk_temporada
  JOIN fut.dim_time tm ON tm.sk_time = p.sk_time
 GROUP BY l.cod_liga, l.nome_liga, t.cod_temporada, tm.nome_time;
GO

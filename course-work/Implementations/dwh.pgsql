CREATE SCHEMA IF NOT EXISTS dwh;

CREATE TABLE dwh.dim_date (
    date_key INT PRIMARY KEY,
    full_date DATE NOT NULL UNIQUE,
    day_of_month INT NOT NULL,
    month_num INT NOT NULL,
    month_name VARCHAR(20) NOT NULL,
    quarter_num INT NOT NULL,
    year_num INT NOT NULL,
    is_weekend BOOLEAN NOT NULL
);

CREATE TABLE dwh.dim_user (
    user_key SERIAL PRIMARY KEY,
    user_id BIGINT NOT NULL UNIQUE,
    username VARCHAR(50) NOT NULL,
    country VARCHAR(50) NOT NULL,
    registration_date DATE NOT NULL
);

CREATE TABLE dwh.dim_time_control (
    time_control_key SERIAL PRIMARY KEY,
    time_control_name VARCHAR(30) NOT NULL UNIQUE,
    pace_category VARCHAR(30) NOT NULL
);

CREATE TABLE dwh.dim_game_outcome (
    outcome_key SERIAL PRIMARY KEY,
    result_code VARCHAR(15) NOT NULL,
    status VARCHAR(30) NOT NULL,
    winner_color VARCHAR(20) NOT NULL,
    UNIQUE (result_code, status)
);

CREATE TABLE dwh.dim_tournament (
    tournament_key SERIAL PRIMARY KEY,
    tournament_id BIGINT NOT NULL UNIQUE,
    tournament_name VARCHAR(120) NOT NULL,
    entry_requirements VARCHAR(200),
    duration_days INT NOT NULL
);

CREATE TABLE dwh.dim_puzzle (
    puzzle_key SERIAL PRIMARY KEY,
    puzzle_id BIGINT NOT NULL UNIQUE,
    difficulty VARCHAR(20) NOT NULL,
    puzzle_rating INT NOT NULL,
    solution_moves_count INT NOT NULL
);

CREATE TABLE dwh.fact_games (
    game_fact_id SERIAL PRIMARY KEY,
    game_id BIGINT NOT NULL UNIQUE,
    date_key INT NOT NULL REFERENCES dwh.dim_date(date_key),
    white_user_key INT NOT NULL REFERENCES dwh.dim_user(user_key),
    black_user_key INT NOT NULL REFERENCES dwh.dim_user(user_key),
    time_control_key INT NOT NULL REFERENCES dwh.dim_time_control(time_control_key),
    outcome_key INT NOT NULL REFERENCES dwh.dim_game_outcome(outcome_key),
    total_moves INT NOT NULL,
    duration_seconds INT NOT NULL,
    white_points NUMERIC(2,1) NOT NULL,
    black_points NUMERIC(2,1) NOT NULL
);

CREATE TABLE dwh.fact_tournament_results (
    tournament_fact_id SERIAL PRIMARY KEY,
    date_key INT NOT NULL REFERENCES dwh.dim_date(date_key),
    tournament_key INT NOT NULL REFERENCES dwh.dim_tournament(tournament_key),
    user_key INT NOT NULL REFERENCES dwh.dim_user(user_key),
    score NUMERIC(4,2) NOT NULL,
    final_position INT,
    is_podium INT NOT NULL
);

CREATE TABLE dwh.fact_puzzle_attempts (
    attempt_fact_id SERIAL PRIMARY KEY,
    attempt_id BIGINT NOT NULL UNIQUE,
    date_key INT NOT NULL REFERENCES dwh.dim_date(date_key),
    user_key INT NOT NULL REFERENCES dwh.dim_user(user_key),
    puzzle_key INT NOT NULL REFERENCES dwh.dim_puzzle(puzzle_key),
    is_solved INT NOT NULL,
    time_spent_seconds INT NOT NULL
);

INSERT INTO dwh.dim_date (date_key, full_date, day_of_month, month_num, month_name, quarter_num, year_num, is_weekend)
SELECT
    TO_CHAR(d, 'YYYYMMDD')::INT AS date_key,
    d::DATE AS full_date,
    EXTRACT(DAY FROM d)::INT AS day_of_month,
    EXTRACT(MONTH FROM d)::INT AS month_num,
    TO_CHAR(d, 'Month') AS month_name,
    EXTRACT(QUARTER FROM d)::INT AS quarter_num,
    EXTRACT(YEAR FROM d)::INT AS year_num,
    EXTRACT(ISODOW FROM d) IN (6, 7) AS is_weekend
FROM generate_series('2025-01-01'::DATE, '2025-12-31'::DATE, '1 day'::INTERVAL) d;

INSERT INTO dwh.dim_user (user_id, username, country, registration_date)
SELECT user_id, username, COALESCE(country, 'Unknown'), registration_date::DATE
FROM public.users;

INSERT INTO dwh.dim_time_control (time_control_name, pace_category)
SELECT DISTINCT
    time_control,
    CASE WHEN time_control IN ('Bullet', 'Blitz') THEN 'Fast' ELSE 'Standard' END
FROM public.games;

INSERT INTO dwh.dim_game_outcome (result_code, status, winner_color)
SELECT DISTINCT
    COALESCE(result, 'Ongoing'),
    status,
    CASE
        WHEN result = '1-0' THEN 'White'
        WHEN result = '0-1' THEN 'Black'
        WHEN result = '1/2-1/2' THEN 'Draw'
        ELSE 'None'
    END
FROM public.games;

INSERT INTO dwh.dim_tournament (tournament_id, tournament_name, entry_requirements, duration_days)
SELECT
    tournament_id,
    name,
    entry_requirements,
    GREATEST(1, EXTRACT(DAY FROM (end_date - start_date))::INT)
FROM public.tournaments;

INSERT INTO dwh.dim_puzzle (puzzle_id, difficulty, puzzle_rating, solution_moves_count)
SELECT
    puzzle_id,
    difficulty,
    rating,
    array_length(string_to_array(trim(correct_solution), ' '), 1)
FROM public.puzzles;

INSERT INTO dwh.fact_games (
    game_id, date_key, white_user_key, black_user_key,
    time_control_key, outcome_key, total_moves, duration_seconds,
    white_points, black_points
)
SELECT
    g.game_id,
    TO_CHAR(g.start_date, 'YYYYMMDD')::INT,
    wu.user_key,
    bu.user_key,
    tc.time_control_key,
    oc.outcome_key,
    COUNT(m.move_id)::INT AS total_moves,
    COALESCE(EXTRACT(EPOCH FROM (g.end_date - g.start_date))::INT, 0) AS duration_seconds,
    CASE WHEN g.result = '1-0' THEN 1.0 WHEN g.result = '1/2-1/2' THEN 0.5 ELSE 0.0 END,
    CASE WHEN g.result = '0-1' THEN 1.0 WHEN g.result = '1/2-1/2' THEN 0.5 ELSE 0.0 END
FROM public.games g
JOIN dwh.dim_user wu ON wu.user_id = g.white_user_id
JOIN dwh.dim_user bu ON bu.user_id = g.black_user_id
JOIN dwh.dim_time_control tc ON tc.time_control_name = g.time_control
JOIN dwh.dim_game_outcome oc ON oc.result_code = COALESCE(g.result, 'Ongoing') AND oc.status = g.status
LEFT JOIN public.moves m ON m.game_id = g.game_id
GROUP BY g.game_id, g.start_date, g.end_date, g.result, wu.user_key, bu.user_key, tc.time_control_key, oc.outcome_key;

INSERT INTO dwh.fact_tournament_results (date_key, tournament_key, user_key, score, final_position, is_podium)
SELECT
    TO_CHAR(tp.registration_date, 'YYYYMMDD')::INT,
    dt.tournament_key,
    du.user_key,
    tp.score,
    tp.final_position,
    CASE WHEN tp.final_position <= 3 THEN 1 ELSE 0 END
FROM public.tournament_participants tp
JOIN dwh.dim_tournament dt ON dt.tournament_id = tp.tournament_id
JOIN dwh.dim_user du ON du.user_id = tp.user_id;

INSERT INTO dwh.fact_puzzle_attempts (attempt_id, date_key, user_key, puzzle_key, is_solved, time_spent_seconds)
SELECT
    pa.attempt_id,
    TO_CHAR(pa.attempt_date, 'YYYYMMDD')::INT,
    du.user_key,
    dp.puzzle_key,
    CASE WHEN pa.is_correct THEN 1 ELSE 0 END,
    pa.time_spent
FROM public.puzzle_attempts pa
JOIN dwh.dim_user du ON du.user_id = pa.user_id
JOIN dwh.dim_puzzle dp ON dp.puzzle_id = pa.puzzle_id;

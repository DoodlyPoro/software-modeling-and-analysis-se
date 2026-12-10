CREATE TABLE users (
    user_id BIGSERIAL PRIMARY KEY,
    username VARCHAR(50) NOT NULL UNIQUE,
    email VARCHAR(255) NOT NULL UNIQUE,
    password_hash VARCHAR(255) NOT NULL,
    registration_date TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    country VARCHAR(100)
);

CREATE TABLE games (
    game_id BIGSERIAL PRIMARY KEY,
    white_user_id BIGINT NOT NULL REFERENCES users(user_id) ON DELETE RESTRICT,
    black_user_id BIGINT NOT NULL REFERENCES users(user_id) ON DELETE RESTRICT,
    start_date TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    end_date TIMESTAMPTZ,
    time_control VARCHAR(50) NOT NULL,
    result VARCHAR(20),
    status VARCHAR(30) NOT NULL DEFAULT 'in_progress',
    CONSTRAINT chk_different_players CHECK (white_user_id <> black_user_id),
    CONSTRAINT chk_game_dates CHECK (end_date IS NULL OR end_date >= start_date)
);

CREATE TABLE moves (
    move_id BIGSERIAL PRIMARY KEY,
    game_id BIGINT NOT NULL REFERENCES games(game_id) ON DELETE CASCADE,
    move_number INT NOT NULL,
    move_notation VARCHAR(20) NOT NULL,
    move_time TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    CONSTRAINT uq_game_move_number UNIQUE (game_id, move_number),
    CONSTRAINT chk_move_number_positive CHECK (move_number > 0)
);

CREATE TABLE tournaments (
    tournament_id BIGSERIAL PRIMARY KEY,
    name VARCHAR(150) NOT NULL,
    start_date TIMESTAMPTZ NOT NULL,
    end_date TIMESTAMPTZ NOT NULL,
    entry_requirements TEXT,
    CONSTRAINT chk_tournament_dates CHECK (end_date >= start_date)
);

CREATE TABLE tournament_participants (
    participant_id BIGSERIAL PRIMARY KEY,
    user_id BIGINT NOT NULL REFERENCES users(user_id) ON DELETE CASCADE,
    tournament_id BIGINT NOT NULL REFERENCES tournaments(tournament_id) ON DELETE CASCADE,
    registration_date TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    final_position INT,
    score NUMERIC(6, 2) NOT NULL DEFAULT 0,
    CONSTRAINT uq_user_tournament UNIQUE (user_id, tournament_id),
    CONSTRAINT chk_final_position CHECK (final_position IS NULL OR final_position > 0),
    CONSTRAINT chk_score_non_negative CHECK (score >= 0)
);

CREATE TABLE ratings (
    rating_id BIGSERIAL PRIMARY KEY,
    user_id BIGINT NOT NULL REFERENCES users(user_id) ON DELETE CASCADE,
    rating_value INT NOT NULL,
    rating_date TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    rating_type VARCHAR(30) NOT NULL,
    CONSTRAINT chk_rating_value CHECK (rating_value >= 0)
);

CREATE TABLE puzzles (
    puzzle_id BIGSERIAL PRIMARY KEY,
    difficulty VARCHAR(30) NOT NULL,
    rating INT NOT NULL,
    correct_solution TEXT NOT NULL,
    CONSTRAINT chk_puzzle_rating CHECK (rating >= 0)
);

CREATE TABLE puzzle_attempts (
    attempt_id BIGSERIAL PRIMARY KEY,
    user_id BIGINT NOT NULL REFERENCES users(user_id) ON DELETE CASCADE,
    puzzle_id BIGINT NOT NULL REFERENCES puzzles(puzzle_id) ON DELETE CASCADE,
    attempt_date TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    is_correct BOOLEAN NOT NULL,
    time_spent INT NOT NULL,
    CONSTRAINT chk_time_spent CHECK (time_spent >= 0)
);

CREATE TABLE friendships (
    friendship_id BIGSERIAL PRIMARY KEY,
    sender_user_id BIGINT NOT NULL REFERENCES users(user_id) ON DELETE CASCADE,
    receiver_user_id BIGINT NOT NULL REFERENCES users(user_id) ON DELETE CASCADE,
    request_date TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    status VARCHAR(30) NOT NULL DEFAULT 'pending',
    CONSTRAINT chk_not_self_friend CHECK (sender_user_id <> receiver_user_id),
    CONSTRAINT uq_sender_receiver UNIQUE (sender_user_id, receiver_user_id)
);

CREATE INDEX idx_games_white_user ON games(white_user_id);
CREATE INDEX idx_games_black_user ON games(black_user_id);
CREATE INDEX idx_moves_game ON moves(game_id);
CREATE INDEX idx_tp_user ON tournament_participants(user_id);
CREATE INDEX idx_tp_tournament ON tournament_participants(tournament_id);
CREATE INDEX idx_ratings_user_date ON ratings(user_id, rating_date DESC);
CREATE INDEX idx_pa_user ON puzzle_attempts(user_id);
CREATE INDEX idx_pa_puzzle ON puzzle_attempts(puzzle_id);
CREATE INDEX idx_friendships_sender ON friendships(sender_user_id);
CREATE INDEX idx_friendships_receiver ON friendships(receiver_user_id);

-- FUNCTION
CREATE OR REPLACE FUNCTION fn_user_puzzle_accuracy(p_user_id BIGINT)
RETURNS NUMERIC(5, 2)
LANGUAGE plpgsql
AS $$
DECLARE
    v_total_attempts BIGINT;
    v_correct_attempts BIGINT;
BEGIN
    SELECT COUNT(*), COUNT(*) FILTER (WHERE is_correct = TRUE)
    INTO v_total_attempts, v_correct_attempts
    FROM puzzle_attempts
    WHERE user_id = p_user_id;

    IF v_total_attempts = 0 THEN
        RETURN 0.00;
    END IF;

    RETURN ROUND((v_correct_attempts::NUMERIC / v_total_attempts::NUMERIC) * 100, 2);
END;
$$;

--PROCEDURE
CREATE OR REPLACE PROCEDURE sp_finish_game(
    p_game_id BIGINT,
    p_result VARCHAR(20),
    p_white_new_rating INT DEFAULT NULL,
    p_black_new_rating INT DEFAULT NULL,
    p_tournament_id BIGINT DEFAULT NULL
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_white_user_id BIGINT;
    v_black_user_id BIGINT;
    v_time_control VARCHAR(50);
    v_white_points NUMERIC(6, 2) := 0;
    v_black_points NUMERIC(6, 2) := 0;
BEGIN
    SELECT white_user_id, black_user_id, time_control
    INTO v_white_user_id, v_black_user_id, v_time_control
    FROM games
    WHERE game_id = p_game_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Game with ID % does not exist', p_game_id;
    END IF;

    UPDATE games
    SET status = 'finished',
        result = p_result,
        end_date = COALESCE(end_date, NOW())
    WHERE game_id = p_game_id;

    IF p_white_new_rating IS NOT NULL THEN
        INSERT INTO ratings (user_id, rating_value, rating_date, rating_type)
        VALUES (v_white_user_id, p_white_new_rating, NOW(), v_time_control);
    END IF;

    IF p_black_new_rating IS NOT NULL THEN
        INSERT INTO ratings (user_id, rating_value, rating_date, rating_type)
        VALUES (v_black_user_id, p_black_new_rating, NOW(), v_time_control);
    END IF;
END;
$$;

--TRIGGER
CREATE OR REPLACE FUNCTION fn_trg_before_insert_move()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
DECLARE
    v_game_status VARCHAR(30);
    v_next_move_num INT;
BEGIN
    SELECT status
    INTO v_game_status
    FROM games
    WHERE game_id = NEW.game_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Game % does not exist', NEW.game_id;
    END IF;

    IF v_game_status <> 'in_progress' THEN
        RAISE EXCEPTION 'Cannot add move to game % because status is %', NEW.game_id, v_game_status;
    END IF;

    IF NEW.move_number IS NULL OR NEW.move_number <= 0 THEN
        SELECT COALESCE(MAX(move_number), 0) + 1
        INTO v_next_move_num
        FROM moves
        WHERE game_id = NEW.game_id;

        IF NEW.move_number IS NULL OR NEW.move_number < v_next_move_num THEN
            NEW.move_number := v_next_move_num;
        END IF;
    END IF;

    IF NEW.move_time IS NULL THEN
        NEW.move_time := NOW();
    END IF;

    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_before_insert_move
BEFORE INSERT ON moves
FOR EACH ROW
EXECUTE FUNCTION fn_trg_before_insert_move();

-- function call
SELECT fn_user_puzzle_accuracy(1);
select * from puzzle_attempts;

-- procedure call
CALL sp_finish_game(1, '1-0', 1700, 1680, 1);
select * from games;
select * from ratings;
select * from tournament_participants;

--trigger tests
INSERT INTO moves (game_id, move_number, move_notation)
VALUES (23, 0, 'Bg2');

select * from moves;

SELECT move_id, game_id, move_number, move_notation, move_time
FROM moves
WHERE game_id = 23
ORDER BY move_number;

INSERT INTO moves (game_id, move_number, move_notation)
VALUES (21, 7, 'Nf6');

--INSERTS
INSERT INTO users (username, email, password_hash, registration_date, country) VALUES
('ivan_petrov', 'ivan.petrov@chesshub.bg', '$2b$12$hash_ivan_123', '2025-01-10 10:15:00+02', 'Bulgaria'),
('elena_georgieva', 'elena.g@chesshub.bg', '$2b$12$hash_elena_456', '2025-01-14 18:30:00+02', 'Bulgaria'),
('magnus_fan99', 'alex.kovacs@chesshub.eu', '$2b$12$hash_alex_789', '2025-02-02 12:00:00+02', 'Romania'),
('sofia_tactics', 'sofia.dimitrova@chesshub.bg', '$2b$12$hash_sofia_321', '2025-02-19 09:45:00+02', 'Bulgaria'),
('nikolay_endgame', 'n.stoyanov@chesshub.bg', '$2b$12$hash_nik_654', '2025-03-05 20:10:00+02', 'Bulgaria'),
('katerina_blitz', 'kat.novak@chesshub.eu', '$2b$12$hash_kat_987', '2025-03-18 14:20:00+02', 'Serbia'),
('georgi_opening', 'g.todorov@chesshub.bg', '$2b$12$hash_georgi_147', '2025-04-01 11:05:00+03', 'Bulgaria'),
('maria_queen', 'm.vasileva@chesshub.bg', '$2b$12$hash_maria_258', '2025-04-12 16:40:00+03', 'Bulgaria');

INSERT INTO ratings (user_id, rating_value, rating_date, rating_type) VALUES
(1, 1650, '2025-01-10 10:20:00+02', 'Rapid'),
(1, 1580, '2025-01-10 10:20:00+02', 'Blitz'),
(2, 1720, '2025-01-14 18:35:00+02', 'Rapid'),
(2, 1690, '2025-01-14 18:35:00+02', 'Blitz'),
(3, 1810, '2025-02-02 12:05:00+02', 'Rapid'),
(4, 1540, '2025-02-19 09:50:00+02', 'Blitz'),
(5, 1900, '2025-03-05 20:15:00+02', 'Classical'),
(6, 1620, '2025-03-18 14:25:00+02', 'Blitz'),
(7, 1490, '2025-04-01 11:10:00+03', 'Rapid'),
(8, 1760, '2025-04-12 16:45:00+03', 'Rapid');

INSERT INTO tournaments (name, start_date, end_date, entry_requirements) VALUES
('Plovdiv Spring Rapid Open', '2025-05-01 10:00:00+03', '2025-05-03 18:00:00+03', 'Minimum Rapid rating 1450'),
('Balkan Blitz Arena', '2025-05-15 19:00:00+03', '2025-05-15 22:00:00+03', 'Open to all verified accounts'),
('Summer ChessHub Masters', '2025-06-10 14:00:00+03', '2025-06-14 20:00:00+03', 'Minimum rating 1700');

INSERT INTO tournament_participants (user_id, tournament_id, registration_date, final_position, score) VALUES
(1, 4, '2025-04-25 12:00:00+03', 2, 3.50),
(2, 4, '2025-04-26 09:30:00+03', 1, 4.50),
(3, 4, '2025-04-27 15:10:00+03', 3, 3.00),
(7, 4, '2025-04-28 18:45:00+03', 4, 1.00),
(2, 5, '2025-05-14 11:00:00+03', 2, 5.00),
(4, 5, '2025-05-14 13:20:00+03', 3, 4.00),
(6, 5, '2025-05-15 10:05:00+03', 1, 6.00),
(2, 6, '2025-06-01 10:00:00+03', NULL, 0.00),
(3, 6, '2025-06-02 14:00:00+03', NULL, 0.00),
(5, 6, '2025-06-03 16:30:00+03', NULL, 0.00),
(8, 6, '2025-06-04 19:15:00+03', NULL, 0.00);

INSERT INTO games (white_user_id, black_user_id, start_date, time_control, status) VALUES
(1, 2, '2025-05-01 10:15:00+03', 'Rapid', 'in_progress'),
(3, 7, '2025-05-01 11:30:00+03', 'Rapid', 'in_progress'),
(4, 6, '2025-05-15 19:10:00+03', 'Blitz', 'in_progress'),
(5, 8, '2025-06-10 14:05:00+03', 'Classical', 'in_progress'),
(1, 3, '2025-06-11 17:00:00+03', 'Rapid', 'in_progress');

INSERT INTO moves (game_id, move_number, move_notation, move_time) VALUES
(1, 1, 'e4',  '2025-05-01 10:15:05+03'),
(1, 2, 'e5',  '2025-05-01 10:15:12+03'),
(1, 3, 'Nf3', '2025-05-01 10:15:20+03'),
(1, 4, 'Nc6', '2025-05-01 10:15:29+03'),
(1, 5, 'Bc4', '2025-05-01 10:15:40+03'),
(1, 6, 'Bc5', '2025-05-01 10:15:52+03');

INSERT INTO moves (game_id, move_number, move_notation, move_time) VALUES
(2, 1, 'e4',  '2025-05-01 11:30:04+03'),
(2, 2, 'c5',  '2025-05-01 11:30:11+03'),
(2, 3, 'Nf3', '2025-05-01 11:30:19+03'),
(2, 4, 'd6',  '2025-05-01 11:30:28+03'),
(2, 5, 'd4',  '2025-05-01 11:30:35+03'),
(2, 6, 'cxd4','2025-05-01 11:30:44+03');

INSERT INTO moves (game_id, move_number, move_notation, move_time) VALUES
(3, 1, 'd4',  '2025-05-15 19:10:03+03'),
(3, 2, 'd5',  '2025-05-15 19:10:07+03'),
(3, 3, 'c4',  '2025-05-15 19:10:12+03'),
(3, 4, 'e6',  '2025-05-15 19:10:18+03');

INSERT INTO moves (game_id, move_number, move_notation) VALUES
(4, 1, 'e4'),
(4, 2, 'c6'),
(4, 3, 'd4'),
(4, 4, 'd5');

INSERT INTO moves (game_id, move_number, move_notation) VALUES
(5, 1, 'Nf3'),
(5, 2, 'Nf6'),
(5, 3, 'g3');

CALL sp_finish_game(1, '0-1', 1640, 1732, 1);
CALL sp_finish_game(2, '1-0', 1818, 1482, 1);
CALL sp_finish_game(3, '1/2-1/2', 1542, 1618, 2);

INSERT INTO puzzles (difficulty, rating, correct_solution) VALUES
('Easy',   1150, 'Qxf7#'),
('Easy',   1280, 'Rd8+ Rxd8 Rxd8#'),
('Medium', 1550, 'Nxe5 dxe5 Bxf7+ Kxf7 Qxd8'),
('Medium', 1680, 'Bxh7+ Kxh7 Ng5+ Kg8 Qh5'),
('Hard',   1950, 'Rxe6 fxe6 Qxe6+ Kh8 Nf7+ Kg8 Nh6+ Kh8 Qg8+ Rxg8 Nf7#'),
('Hard',   2100, 'Qa8+ Bxa8 Rxa8+ Bf8 Rxf8#');

INSERT INTO puzzle_attempts (user_id, puzzle_id, attempt_date, is_correct, time_spent) VALUES
(1, 1, '2025-05-04 14:10:00+03', TRUE,  12),
(1, 3, '2025-05-04 14:12:00+03', TRUE,  38),
(1, 5, '2025-05-04 14:15:00+03', FALSE, 95),
(2, 1, '2025-05-05 19:00:00+03', TRUE,  8),
(2, 4, '2025-05-05 19:02:00+03', TRUE,  29),
(2, 5, '2025-05-05 19:05:00+03', TRUE,  64),
(3, 3, '2025-05-06 10:30:00+03', TRUE,  25),
(3, 6, '2025-05-06 10:34:00+03', FALSE, 110),
(4, 1, '2025-05-07 16:20:00+03', TRUE,  15),
(4, 2, '2025-05-07 16:22:00+03', FALSE, 42),
(5, 5, '2025-05-08 21:00:00+03', TRUE,  47),
(5, 6, '2025-05-08 21:03:00+03', TRUE,  58),
(7, 1, '2025-05-09 12:15:00+03', FALSE, 30),
(8, 4, '2025-05-10 18:40:00+03', TRUE,  33);

INSERT INTO friendships (sender_user_id, receiver_user_id, request_date, status) VALUES
(1, 2, '2025-01-16 11:00:00+02', 'accepted'),
(1, 3, '2025-02-05 15:20:00+02', 'accepted'),
(2, 4, '2025-02-21 19:10:00+02', 'accepted'),
(3, 5, '2025-03-08 09:45:00+02', 'pending'),
(4, 6, '2025-03-20 17:30:00+02', 'accepted'),
(7, 1, '2025-04-03 13:15:00+03', 'pending'),
(8, 2, '2025-04-15 20:00:00+03', 'accepted'),
(6, 5, '2025-04-22 10:50:00+03', 'declined');

select * from users
DELIMITER //

CREATE PROCEDURE lock_room_command(
    IN p_room BIGINT UNSIGNED, IN p_actor BIGINT UNSIGNED, IN p_epoch BIGINT UNSIGNED,
    IN p_role VARCHAR(16), IN p_request CHAR(36) CHARACTER SET ascii COLLATE ascii_bin,
    OUT current_seq BIGINT UNSIGNED, OUT previous_seq BIGINT UNSIGNED
)
SQL SECURITY INVOKER
BEGIN
    DECLARE permitted BIGINT UNSIGNED;
    SELECT room_seq INTO current_seq FROM rooms WHERE room_id = p_room AND status = 'open' FOR UPDATE;
    IF current_seq IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ROOM_NOT_OPEN';
    END IF;

    SELECT members.user_id INTO permitted
    FROM room_members AS members JOIN users ON users.user_id = members.user_id
    WHERE members.room_id = p_room AND members.user_id = p_actor
        AND members.session_epoch = p_epoch AND p_epoch > 0
        AND (p_role = 'maintenance' OR (members.member_role = p_role AND users.disabled_at IS NULL)) FOR UPDATE;
    IF permitted IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'NOT_AUTHORIZED';
    END IF;
    SELECT MAX(room_seq) INTO previous_seq FROM room_events WHERE room_id = p_room AND request_id = p_request;
END//

CREATE PROCEDURE set_room_device(
    IN p_room BIGINT UNSIGNED, IN p_actor BIGINT UNSIGNED, IN p_epoch BIGINT UNSIGNED,
    IN p_request CHAR(36) CHARACTER SET ascii COLLATE ascii_bin,
    IN p_kind VARCHAR(16) CHARACTER SET ascii COLLATE ascii_bin, IN p_device INT UNSIGNED,
    IN p_expected_seq BIGINT UNSIGNED, IN p_value VARCHAR(64) CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_bin
)
SQL SECURITY INVOKER
BEGIN
    DECLARE current_seq BIGINT UNSIGNED;
    DECLARE device_seq BIGINT UNSIGNED;
    DECLARE previous_seq BIGINT UNSIGNED;
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        ROLLBACK;
        RESIGNAL;
    END;

    START TRANSACTION;
    CALL lock_room_command(p_room, p_actor, p_epoch, 'dispatcher', p_request, current_seq, previous_seq);
    IF p_kind IS NULL OR p_kind NOT IN ('signal', 'junction') OR p_value IS NULL OR p_expected_seq IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'BAD_DEVICE_COMMAND';
    END IF;

    IF previous_seq IS NOT NULL THEN
        IF NOT EXISTS (
            SELECT 1 FROM room_events WHERE room_id = p_room AND room_seq = previous_seq
                AND event_type = 'device.changed' AND actor_user_id = p_actor
                AND payload->>'$.kind' = p_kind AND payload->>'$.deviceId' = CAST(p_device AS CHAR)
                AND payload->>'$.value' = p_value AND payload->>'$.expectedSeq' = CAST(p_expected_seq AS CHAR)
        ) THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'REQUEST_ID_REUSED';
        END IF;
        SET current_seq = previous_seq;
    ELSE
        SELECT changed_seq INTO device_seq FROM room_devices
        WHERE room_id = p_room AND device_kind = p_kind AND device_id = p_device FOR UPDATE;
        IF device_seq IS NULL THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'DEVICE_NOT_FOUND';
        END IF;
        IF device_seq <> p_expected_seq THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'STALE_DEVICE';
        END IF;

        SET current_seq = current_seq + 1;
        UPDATE room_devices SET value_code = p_value, changed_seq = current_seq
        WHERE room_id = p_room AND device_kind = p_kind AND device_id = p_device;
        UPDATE rooms SET room_seq = current_seq WHERE room_id = p_room;
        INSERT INTO room_events (room_id, room_seq, actor_user_id, request_id, event_type, payload)
        VALUES (p_room, current_seq, p_actor, p_request, 'device.changed',
            JSON_OBJECT('kind', p_kind, 'deviceId', p_device, 'value', p_value,
                'expectedSeq', CAST(p_expected_seq AS CHAR)));
    END IF;
    COMMIT;
    SELECT current_seq AS room_seq, previous_seq IS NOT NULL AS replayed;
END//

CREATE PROCEDURE claim_train(
    IN p_room BIGINT UNSIGNED, IN p_actor BIGINT UNSIGNED, IN p_epoch BIGINT UNSIGNED,
    IN p_request CHAR(36) CHARACTER SET ascii COLLATE ascii_bin,
    IN p_spawn CHAR(36) CHARACTER SET ascii COLLATE ascii_bin,
    IN p_seat TINYINT UNSIGNED, IN p_formation JSON,
    IN p_pose_seq BIGINT UNSIGNED, IN p_poses JSON, IN p_speed DOUBLE
)
SQL SECURITY INVOKER
BEGIN
    DECLARE current_seq BIGINT UNSIGNED;
    DECLARE previous_seq BIGINT UNSIGNED;
    DECLARE assigned_id BIGINT UNSIGNED;
    DECLARE event_data JSON;
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        ROLLBACK;
        RESIGNAL;
    END;

    START TRANSACTION;
    CALL lock_room_command(p_room, p_actor, p_epoch, 'driver', p_request, current_seq, previous_seq);
    SET event_data = JSON_OBJECT('ownerUserId', CAST(p_actor AS CHAR), 'seatCarIndex', p_seat,
        'formation', p_formation, 'poseEpoch', CAST(p_epoch AS CHAR), 'poseSeq', CAST(p_pose_seq AS CHAR),
        'poses', p_poses, 'speedMps', p_speed);
    IF previous_seq IS NOT NULL THEN
        SELECT trains.train_id INTO assigned_id FROM trains
        JOIN room_events ON room_events.room_id = trains.room_id AND room_events.room_seq = trains.claimed_seq
        WHERE trains.room_id = p_room AND trains.owner_user_id = p_actor AND trains.spawn_id = p_spawn
            AND trains.claimed_seq = previous_seq AND room_events.event_type = 'train.claimed'
            AND JSON_REMOVE(room_events.payload, '$.trainId') = event_data;
        IF assigned_id IS NULL THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'REQUEST_ID_REUSED';
        END IF;
        SET current_seq = previous_seq;
    ELSE
        IF EXISTS (SELECT 1 FROM trains WHERE room_id = p_room AND active_owner_id = p_actor) THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'TRAIN_ALREADY_OWNED';
        END IF;
        IF EXISTS (SELECT 1 FROM trains WHERE room_id = p_room AND spawn_id = p_spawn) THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'SPAWN_ALREADY_USED';
        END IF;
        SET current_seq = current_seq + 1;
        INSERT INTO trains (room_id, owner_user_id, spawn_id, seat_car_index, formation, claimed_seq,
            pose_epoch, pose_seq, pose_at, poses, speed_mps)
        VALUES (p_room, p_actor, p_spawn, p_seat, p_formation, current_seq,
            p_epoch, p_pose_seq, CURRENT_TIMESTAMP(3), p_poses, p_speed);
        SET assigned_id = LAST_INSERT_ID();
        UPDATE rooms SET room_seq = current_seq WHERE room_id = p_room;
        INSERT INTO room_events (room_id, room_seq, actor_user_id, request_id, event_type, payload)
        VALUES (p_room, current_seq, p_actor, p_request, 'train.claimed',
            JSON_SET(event_data, '$.trainId', CAST(assigned_id AS CHAR)));
    END IF;
    COMMIT;
    SELECT current_seq AS room_seq, assigned_id AS train_id, previous_seq IS NOT NULL AS replayed;
END//

CREATE PROCEDURE release_train(
    IN p_room BIGINT UNSIGNED, IN p_owner BIGINT UNSIGNED, IN p_epoch BIGINT UNSIGNED,
    IN p_request CHAR(36) CHARACTER SET ascii COLLATE ascii_bin,
    IN p_train BIGINT UNSIGNED, IN p_reason VARCHAR(16) CHARACTER SET ascii COLLATE ascii_bin
)
SQL SECURITY INVOKER
BEGIN
    DECLARE current_seq BIGINT UNSIGNED;
    DECLARE previous_seq BIGINT UNSIGNED;
    DECLARE triggered_by_server BOOLEAN;
    DECLARE event_data JSON;
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        ROLLBACK;
        RESIGNAL;
    END;

    START TRANSACTION;
    IF p_reason IS NULL OR p_reason NOT IN ('despawn', 'world_change', 'timeout', 'room_closed') THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'BAD_RELEASE_REASON';
    END IF;
    SET triggered_by_server = p_reason IN ('timeout', 'room_closed');
    CALL lock_room_command(p_room, p_owner, p_epoch, IF(triggered_by_server, 'maintenance', 'driver'),
        p_request, current_seq, previous_seq);
    SET event_data = JSON_OBJECT('trainId', CAST(p_train AS CHAR), 'ownerUserId', CAST(p_owner AS CHAR),
        'reason', p_reason);
    IF previous_seq IS NOT NULL THEN
        IF NOT EXISTS (SELECT 1 FROM room_events WHERE room_id = p_room AND room_seq = previous_seq
            AND event_type = 'train.released' AND payload = event_data) THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'REQUEST_ID_REUSED';
        END IF;
        SET current_seq = previous_seq;
    ELSE
        SET current_seq = current_seq + 1;
        UPDATE trains SET released_at = CURRENT_TIMESTAMP(3), released_seq = current_seq, release_reason = p_reason
        WHERE room_id = p_room AND owner_user_id = p_owner AND train_id = p_train AND released_at IS NULL;
        IF ROW_COUNT() <> 1 THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'TRAIN_NOT_OWNED';
        END IF;
        UPDATE rooms SET room_seq = current_seq WHERE room_id = p_room;
        INSERT INTO room_events (room_id, room_seq, actor_user_id, request_id, event_type, payload)
        VALUES (p_room, current_seq, IF(triggered_by_server, NULL, p_owner), p_request, 'train.released', event_data);
    END IF;
    COMMIT;
    SELECT current_seq AS room_seq, previous_seq IS NOT NULL AS replayed;
END//

DELIMITER ;
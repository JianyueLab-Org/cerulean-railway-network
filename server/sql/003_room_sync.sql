DELIMITER //

CREATE PROCEDURE open_room(IN p_room BIGINT UNSIGNED)
SQL SECURITY INVOKER
BEGIN
    DECLARE route_version BIGINT UNSIGNED;
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        ROLLBACK;
        RESIGNAL;
    END;

    START TRANSACTION;
    SELECT route_version_id INTO route_version FROM rooms
    WHERE room_id = p_room AND status = 'preparing' AND room_seq = 0 FOR UPDATE;
    IF route_version IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ROOM_NOT_PREPARING';
    END IF;
    INSERT INTO room_devices (room_id, route_version_id, device_kind, device_id, value_code)
    SELECT p_room, devices.route_version_id, devices.device_kind, devices.device_id, defaults.value_code
    FROM route_devices AS devices
    LEFT JOIN route_device_values AS defaults ON defaults.route_version_id = devices.route_version_id
        AND defaults.device_kind = devices.device_kind AND defaults.initial_device_id = devices.device_id
    WHERE devices.route_version_id = route_version;
    IF ROW_COUNT() = 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'EMPTY_ROUTE';
    END IF;
    UPDATE rooms SET status = 'open' WHERE room_id = p_room;
    COMMIT;
END//

CREATE PROCEDURE join_room(
    IN p_room BIGINT UNSIGNED, IN p_user BIGINT UNSIGNED,
    IN p_route VARCHAR(255) CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_bin,
    IN p_revision INT UNSIGNED, IN p_catalog INT UNSIGNED
)
SQL SECURITY INVOKER
BEGIN
    DECLARE matched_room BIGINT UNSIGNED;
    DECLARE new_epoch BIGINT UNSIGNED;
    DECLARE assigned_role VARCHAR(16);
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        ROLLBACK;
        RESIGNAL;
    END;

    START TRANSACTION;
    SELECT room_id INTO matched_room FROM rooms JOIN route_versions USING (route_version_id, route_id)
    WHERE room_id = p_room AND status = 'open' AND route_id = p_route AND revision = p_revision
        AND vehicle_catalog_revision = p_catalog FOR UPDATE;
    IF matched_room IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ROOM_OR_VERSION_MISMATCH';
    END IF;
    SELECT members.session_epoch + 1, members.member_role INTO new_epoch, assigned_role
    FROM room_members AS members JOIN users USING (user_id)
    WHERE members.room_id = p_room AND members.user_id = p_user AND users.disabled_at IS NULL FOR UPDATE;
    IF new_epoch IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'NOT_AUTHORIZED';
    END IF;
    UPDATE room_members SET session_epoch = new_epoch, last_joined_at = CURRENT_TIMESTAMP(3)
    WHERE room_id = p_room AND user_id = p_user;
    COMMIT;
    SELECT new_epoch AS session_epoch, assigned_role AS member_role;
END//

CREATE PROCEDURE read_room_snapshot(IN p_room BIGINT UNSIGNED)
SQL SECURITY INVOKER
BEGIN
    DECLARE snapshot_seq BIGINT UNSIGNED;
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        ROLLBACK;
        RESIGNAL;
    END;

    SET TRANSACTION ISOLATION LEVEL REPEATABLE READ;
    START TRANSACTION WITH CONSISTENT SNAPSHOT, READ ONLY;
    SELECT room_seq INTO snapshot_seq FROM rooms WHERE room_id = p_room AND status = 'open';
    IF snapshot_seq IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ROOM_NOT_OPEN';
    END IF;
    SELECT rooms.room_id, snapshot_seq AS room_seq, route_id, revision AS route_revision, vehicle_catalog_revision
    FROM rooms JOIN route_versions USING (route_version_id, route_id) WHERE room_id = p_room;
    SELECT device_kind, device_id, value_code, changed_seq
    FROM room_devices WHERE room_id = p_room ORDER BY device_kind, device_id;
    SELECT train_id, owner_user_id, seat_car_index, formation, claimed_seq,
        pose_epoch, pose_seq, pose_at, poses, speed_mps
    FROM trains WHERE room_id = p_room AND released_at IS NULL ORDER BY train_id;
    COMMIT;
END//

CREATE PROCEDURE read_room_events(IN p_room BIGINT UNSIGNED, IN p_after BIGINT UNSIGNED)
SQL SECURITY INVOKER
BEGIN
    DECLARE watermark BIGINT UNSIGNED;
    SELECT room_seq INTO watermark FROM rooms WHERE room_id = p_room AND status = 'open';
    IF watermark IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ROOM_NOT_OPEN';
    END IF;
    IF p_after IS NULL OR p_after > watermark OR (p_after < watermark AND NOT EXISTS (
        SELECT 1 FROM room_events WHERE room_id = p_room AND room_seq = p_after + 1
    )) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'SNAPSHOT_REQUIRED';
    END IF;
    SELECT watermark AS through_seq;
    SELECT room_seq, event_type, payload, occurred_at FROM room_events
    WHERE room_id = p_room AND room_seq > p_after AND room_seq <= watermark ORDER BY room_seq LIMIT 256;
END//

CREATE PROCEDURE save_position_batch(
    IN p_room BIGINT UNSIGNED, IN p_sampled_at DATETIME(3), IN p_samples JSON
)
SQL SECURITY INVOKER
BEGIN
    DECLARE written_count INT;
    DECLARE updated_count INT;
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        ROLLBACK;
        RESIGNAL;
    END;

    IF p_sampled_at IS NULL OR p_samples IS NULL OR JSON_TYPE(p_samples) <> 'ARRAY' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'BAD_POSITION_BATCH';
    END IF;
    START TRANSACTION;
    INSERT INTO positions (room_id, user_id, sampled_at, session_epoch, frame_seq, activity,
        cab_train_id, x_cm, y_cm, z_cm, yaw_deg, speed_mps)
    SELECT p_room, sample.user_id, p_sampled_at, sample.epoch, sample.frame_seq, sample.activity,
        sample.cab_train_id, sample.x_cm, sample.y_cm, sample.z_cm, sample.yaw_deg, sample.speed_mps
    FROM JSON_TABLE(p_samples, '$[*]' COLUMNS (
        user_id BIGINT UNSIGNED PATH '$.userId' ERROR ON EMPTY ERROR ON ERROR,
        epoch BIGINT UNSIGNED PATH '$.epoch' ERROR ON EMPTY ERROR ON ERROR,
        frame_seq BIGINT UNSIGNED PATH '$.frameSeq' ERROR ON EMPTY ERROR ON ERROR,
        activity VARCHAR(12) PATH '$.activity' ERROR ON EMPTY ERROR ON ERROR,
        cab_train_id BIGINT UNSIGNED PATH '$.cabTrainId' NULL ON EMPTY ERROR ON ERROR,
        x_cm DOUBLE PATH '$.xCm' ERROR ON EMPTY ERROR ON ERROR,
        y_cm DOUBLE PATH '$.yCm' ERROR ON EMPTY ERROR ON ERROR,
        z_cm DOUBLE PATH '$.zCm' ERROR ON EMPTY ERROR ON ERROR,
        yaw_deg FLOAT PATH '$.yawDeg' ERROR ON EMPTY ERROR ON ERROR,
        speed_mps DOUBLE PATH '$.speedMps' ERROR ON EMPTY ERROR ON ERROR
    )) AS sample
    JOIN rooms ON rooms.room_id = p_room AND rooms.status = 'open'
    JOIN room_members AS members ON members.room_id = p_room AND members.user_id = sample.user_id
        AND members.session_epoch = sample.epoch AND members.member_role = 'driver'
    JOIN users ON users.user_id = members.user_id AND users.disabled_at IS NULL
    LEFT JOIN trains ON trains.room_id = p_room AND trains.train_id = sample.cab_train_id
        AND trains.owner_user_id = sample.user_id AND trains.released_at IS NULL
    WHERE sample.cab_train_id IS NULL OR trains.train_id IS NOT NULL;
    SET written_count = ROW_COUNT();

    UPDATE trains
    JOIN JSON_TABLE(p_samples, '$[*]' COLUMNS (
        user_id BIGINT UNSIGNED PATH '$.userId' ERROR ON EMPTY ERROR ON ERROR,
        epoch BIGINT UNSIGNED PATH '$.epoch' ERROR ON EMPTY ERROR ON ERROR,
        cab_train_id BIGINT UNSIGNED PATH '$.cabTrainId' NULL ON EMPTY ERROR ON ERROR,
        train_id BIGINT UNSIGNED PATH '$.train.trainId',
        pose_seq BIGINT UNSIGNED PATH '$.train.poseSeq',
        poses JSON PATH '$.train.poses',
        speed_mps DOUBLE PATH '$.train.speedMps'
    )) AS sample ON trains.train_id = sample.train_id AND trains.room_id = p_room
        AND trains.owner_user_id = sample.user_id
    JOIN rooms ON rooms.room_id = p_room AND rooms.status = 'open'
    JOIN room_members AS members ON members.room_id = p_room AND members.user_id = sample.user_id
        AND members.session_epoch = sample.epoch AND members.member_role = 'driver'
    JOIN users ON users.user_id = members.user_id AND users.disabled_at IS NULL
    SET trains.pose_epoch = sample.epoch, trains.pose_seq = sample.pose_seq,
        trains.pose_at = p_sampled_at, trains.poses = sample.poses, trains.speed_mps = sample.speed_mps
    WHERE trains.released_at IS NULL AND (sample.cab_train_id IS NULL OR sample.cab_train_id = trains.train_id)
        AND (trains.pose_epoch < sample.epoch
        OR (trains.pose_epoch = sample.epoch AND trains.pose_seq < sample.pose_seq));
    SET updated_count = ROW_COUNT();
    COMMIT;
    SELECT written_count AS positions_written, updated_count AS trains_updated;
END//

DELIMITER ;
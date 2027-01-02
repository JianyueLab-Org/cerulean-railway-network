DELIMITER //

CREATE PROCEDURE assert_crn(IN passed BOOLEAN, IN failure VARCHAR(128))
BEGIN
    IF NOT (passed <=> TRUE) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = failure;
    END IF;
END//

CREATE PROCEDURE test_crn()
BEGIN
    DECLARE rejected VARCHAR(128);
    DECLARE first_train BIGINT UNSIGNED;
    DECLARE second_train BIGINT UNSIGNED;
    DECLARE device_request CHAR(36) DEFAULT (UUID());
    DECLARE claim_request CHAR(36) DEFAULT (UUID());
    DECLARE release_request CHAR(36) DEFAULT (UUID());
    DECLARE spawn CHAR(36) DEFAULT (UUID());
    DECLARE formation_data JSON;
    DECLARE initial_poses JSON;
    DECLARE player_sample JSON;
    DECLARE next_sample DATETIME(3) DEFAULT '2027-01-02 12:00:00.000';
    DECLARE hash_placeholder VARCHAR(255) DEFAULT (CONCAT('$argon2id$v=19$m=65536,t=3,p=1$', REPEAT('A',22), '$', REPEAT('A',43)));

    CALL assert_crn(DATABASE() = 'crn_check' AND NOT EXISTS (SELECT 1 FROM users)
        AND NOT EXISTS (SELECT 1 FROM route_versions), 'Use a disposable, empty crn_check database');
    INSERT INTO users (user_id, email, password_hash) VALUES
        (1, 'driver@example.invalid', hash_placeholder),
        (2, 'dispatch@example.invalid', hash_placeholder),
        (3, 'other@example.invalid', hash_placeholder);
    BEGIN
        DECLARE CONTINUE HANDLER FOR 3819 SET rejected = 'HASH';
        INSERT INTO users (email, password_hash) VALUES ('invalid@example.invalid', 'not-a-password-hash');
    END;
    CALL assert_crn(rejected = 'HASH', 'Plain text must be rejected');
    BEGIN
        DECLARE CONTINUE HANDLER FOR 1062 SET rejected = 'EMAIL';
        INSERT INTO users (email, password_hash) VALUES ('DRIVER@example.invalid', hash_placeholder);
    END;
    CALL assert_crn(rejected = 'EMAIL', 'Email uniqueness');

    INSERT INTO route_versions (route_version_id, route_id, revision) VALUES (1, '/Test', 7), (2, '/Test', 8);
    INSERT INTO route_devices (route_version_id, device_kind, device_id, source_guid, display_number) VALUES
        (1, 'signal', 1, REPEAT('A',32), 'S1'), (1, 'signal', 2, REPEAT('B',32), 'S1'),
        (1, 'junction', 1, REPEAT('C',32), NULL);
    INSERT INTO route_device_values (route_version_id, device_kind, device_id, value_code, is_initial) VALUES
        (1, 'signal', 1, 'stop', TRUE), (1, 'signal', 1, 'proceed', FALSE),
        (1, 'junction', 1, 'main', TRUE), (1, 'junction', 1, 'branch', FALSE);
    INSERT INTO rooms (room_id, route_id, route_version_id, vehicle_catalog_revision, name)
        VALUES (1, '/Test', 1, 4, 'first');
    BEGIN
        DECLARE CONTINUE HANDLER FOR 1062 SET rejected = 'SCENE';
        INSERT INTO rooms (room_id, route_id, route_version_id, vehicle_catalog_revision, name)
            VALUES (2, '/Test', 2, 4, 'duplicate');
    END;
    CALL assert_crn(rejected = 'SCENE', 'One room per scene across revisions');
    INSERT INTO room_members (room_id, user_id, member_role)
        VALUES (1, 1, 'driver'), (1, 2, 'dispatcher'), (1, 3, 'driver');
    CALL open_room(1);
    CALL assert_crn((SELECT COUNT(*) FROM room_devices) = 3 AND
        (SELECT COUNT(*) FROM room_devices WHERE value_code IS NULL) = 1, 'Initial device state');
    BEGIN
        DECLARE CONTINUE HANDLER FOR SQLSTATE '45000' GET DIAGNOSTICS CONDITION 1 rejected = MESSAGE_TEXT;
        CALL join_room(1, 1, '/Test', 6, 4);
    END;
    CALL assert_crn(rejected = 'ROOM_OR_VERSION_MISMATCH', 'Reject wrong route version');
    CALL join_room(1, 1, '/Test', 7, 4);
    CALL join_room(1, 2, '/Test', 7, 4);
    CALL join_room(1, 3, '/Test', 7, 4);
    BEGIN
        DECLARE CONTINUE HANDLER FOR SQLSTATE '45000' GET DIAGNOSTICS CONDITION 1 rejected = MESSAGE_TEXT;
        CALL set_room_device(1, 1, 1, UUID(), 'signal', 1, 0, 'proceed');
    END;
    CALL assert_crn(rejected = 'NOT_AUTHORIZED', 'Drivers cannot dispatch');
    CALL set_room_device(1, 2, 1, device_request, 'junction', 1, 0, 'branch');
    CALL set_room_device(1, 2, 1, device_request, 'junction', 1, 0, 'branch');
    BEGIN
        DECLARE CONTINUE HANDLER FOR SQLSTATE '45000' GET DIAGNOSTICS CONDITION 1 rejected = MESSAGE_TEXT;
        CALL set_room_device(1, 2, 1, device_request, 'junction', 1, 0, 'main');
    END;
    CALL assert_crn(rejected = 'REQUEST_ID_REUSED', 'Request cannot change on retry');
    BEGIN
        DECLARE CONTINUE HANDLER FOR SQLSTATE '45000' GET DIAGNOSTICS CONDITION 1 rejected = MESSAGE_TEXT;
        CALL set_room_device(1, 2, 1, UUID(), 'junction', 1, 0, 'main');
    END;
    CALL assert_crn(rejected = 'STALE_DEVICE', 'Stale device version');
    BEGIN
        DECLARE CONTINUE HANDLER FOR 1452 SET rejected = 'INVALID_VALUE';
        CALL set_room_device(1, 2, 1, UUID(), 'signal', 1, 0, 'branch');
    END;
    CALL assert_crn(rejected = 'INVALID_VALUE', 'Per-device values');
    CALL set_room_device(1, 2, 1, UUID(), 'signal', 1, 0, 'proceed');
    CALL assert_crn((SELECT room_seq FROM rooms WHERE room_id = 1) = 2 AND
        (SELECT COUNT(*) FROM room_devices WHERE changed_seq > 0) = 2, 'Device change sequences');

    SET formation_data = '[{"vehicleId":7,"reverse":false},{"vehicleId":9,"reverse":true}]';
    SET initial_poses = '[[100,20,0,0,0,0],[-2400,20,0,180,0,0]]';
    CALL claim_train(1, 1, 1, claim_request, spawn, 1, formation_data, 1, initial_poses, 0);
    CALL claim_train(1, 1, 1, claim_request, spawn, 1, formation_data, 1, initial_poses, 0);
    SELECT train_id INTO first_train FROM trains WHERE room_id = 1 AND active_owner_id = 1;
    BEGIN
        DECLARE CONTINUE HANDLER FOR SQLSTATE '45000' GET DIAGNOSTICS CONDITION 1 rejected = MESSAGE_TEXT;
        CALL claim_train(1, 1, 1, UUID(), UUID(), 1, formation_data, 1, initial_poses, 0);
    END;
    CALL assert_crn(rejected = 'TRAIN_ALREADY_OWNED', 'One active train per owner');
    BEGIN
        DECLARE CONTINUE HANDLER FOR SQLSTATE '45000' GET DIAGNOSTICS CONDITION 1 rejected = MESSAGE_TEXT;
        CALL claim_train(1, 3, 1, UUID(), spawn, 1, formation_data, 1, initial_poses, 0);
    END;
    CALL assert_crn(rejected = 'SPAWN_ALREADY_USED', 'Another user cannot claim the same spawn');
    BEGIN
        DECLARE CONTINUE HANDLER FOR 3819 SET rejected = 'BAD_POSES';
        CALL claim_train(1, 3, 1, UUID(), UUID(), 1, formation_data, 1, '[[1,2,3,4,5,6]]', 0);
    END;
    CALL assert_crn(rejected = 'BAD_POSES', 'Require one pose per car');

    SET player_sample = JSON_OBJECT('userId','1', 'epoch','1', 'frameSeq','50', 'activity','driving',
        'cabTrainId', CAST(first_train AS CHAR), 'xCm',100, 'yCm',20, 'zCm',0, 'yawDeg',0, 'speedMps',2,
        'train', JSON_OBJECT('trainId',CAST(first_train AS CHAR), 'poseSeq','51', 'poses',initial_poses, 'speedMps',2));
    CALL save_position_batch(1, next_sample, JSON_ARRAY(player_sample,
        JSON_OBJECT('userId','3', 'epoch','1', 'frameSeq','25', 'activity','walking',
            'xCm',-300, 'yCm',120, 'zCm',0, 'yawDeg',10, 'speedMps',1)));
    SET next_sample = next_sample + INTERVAL 5 SECOND;
    SET player_sample = JSON_SET(JSON_REMOVE(player_sample, '$.cabTrainId'), '$.activity','walking',
        '$.xCm',405, '$.frameSeq','100', '$.train.poseSeq','101', '$.train.speedMps',0);
    CALL save_position_batch(1, next_sample, JSON_ARRAY(player_sample));
    CALL assert_crn((SELECT COUNT(*) FROM positions) = 3 AND
        (SELECT COUNT(*) FROM positions WHERE activity = 'walking' AND cab_train_id IS NULL) = 2 AND
        (SELECT pose_seq FROM trains WHERE active_owner_id = 1) = 101, 'Walking must retain the owned train');
    CALL read_room_snapshot(1);
    CALL join_room(1, 1, '/Test', 7, 4);
    CALL save_position_batch(1, next_sample, JSON_ARRAY(JSON_SET(player_sample, '$.train.poseSeq', '999')));
    CALL assert_crn((SELECT pose_seq FROM trains WHERE train_id = first_train) = 101,
        'Old connection reused an earlier sample');
    BEGIN
        DECLARE CONTINUE HANDLER FOR SQLSTATE '45000' GET DIAGNOSTICS CONDITION 1 rejected = MESSAGE_TEXT;
        CALL release_train(1, 1, 1, UUID(), first_train, 'timeout');
    END;
    CALL assert_crn(rejected = 'NOT_AUTHORIZED', 'An old timeout must not remove a reconnected train');
    CALL save_position_batch(1, next_sample + INTERVAL 5 SECOND, JSON_ARRAY(player_sample));
    CALL assert_crn((SELECT COUNT(*) FROM positions) = 3, 'Ignore old player epochs');
    CALL release_train(1, 1, 2, release_request, first_train, 'despawn');
    CALL release_train(1, 1, 2, release_request, first_train, 'despawn');
    CALL claim_train(1, 1, 2, UUID(), UUID(), 2, formation_data, 1, initial_poses, 0);
    SELECT train_id INTO second_train FROM trains WHERE room_id = 1 AND active_owner_id = 1;
    CALL assert_crn(first_train <> second_train AND (SELECT COUNT(*) FROM trains WHERE released_at IS NULL) = 1,
        'A new cab can be claimed after cleanup');
    CALL read_room_events(1, 3);
    BEGIN
        DECLARE CONTINUE HANDLER FOR SQLSTATE '45000' GET DIAGNOSTICS CONDITION 1 rejected = MESSAGE_TEXT;
        CALL read_room_events(1, 6);
    END;
    CALL assert_crn(rejected = 'SNAPSHOT_REQUIRED', 'Invalid event cursor');
    CALL assert_crn((SELECT room_seq FROM rooms WHERE room_id = 1) = 5 AND
        (SELECT COUNT(*) FROM room_events WHERE room_id = 1) = 5 AND
        (SELECT MAX(room_seq) FROM room_events WHERE room_id = 1) = 5, 'No duplicate or skipped events');
    SELECT 'CRN MySQL checks passed' AS result;
END//

DELIMITER ;
CALL test_crn();
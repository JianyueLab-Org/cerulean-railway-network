CREATE TABLE users (
    user_id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
    email VARCHAR(254) COLLATE utf8mb4_0900_as_ci NOT NULL,
    password_hash VARCHAR(255) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
    created_at DATETIME(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
    disabled_at DATETIME(3) NULL,
    PRIMARY KEY (user_id),
    UNIQUE KEY uq_users_email (email),
    CONSTRAINT ck_users_email CHECK (CHAR_LENGTH(TRIM(email)) > 0 AND email = TRIM(email)),
    CONSTRAINT ck_users_password_hash CHECK (
        REGEXP_LIKE(password_hash,
            '^[$]argon2id[$]v=19[$]m=[1-9][0-9]*,t=[1-9][0-9]*,p=[1-9][0-9]*[$][A-Za-z0-9+/]{22,}[$][A-Za-z0-9+/]{43,}$', 'c')
    )
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_bin;

CREATE TABLE route_versions (
    route_version_id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
    route_id VARCHAR(255) NOT NULL,
    revision INT UNSIGNED NOT NULL,
    PRIMARY KEY (route_version_id),
    UNIQUE KEY uq_version_route (route_version_id, route_id),
    UNIQUE KEY uq_route_revision (route_id, revision),
    CONSTRAINT ck_route_version CHECK (revision > 0 AND CHAR_LENGTH(route_id) > 0)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_bin;

CREATE TABLE rooms (
    room_id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
    route_id VARCHAR(255) NOT NULL,
    route_version_id BIGINT UNSIGNED NOT NULL,
    vehicle_catalog_revision INT UNSIGNED NOT NULL,
    name VARCHAR(100) NOT NULL,
    status ENUM('preparing', 'open', 'closed') NOT NULL DEFAULT 'preparing',
    room_seq BIGINT UNSIGNED NOT NULL DEFAULT 0,
    created_at DATETIME(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
    PRIMARY KEY (room_id),
    UNIQUE KEY uq_scene (route_id),
    UNIQUE KEY uq_room_route (room_id, route_version_id),
    KEY ix_rooms_route_status (route_version_id, status),
    CONSTRAINT fk_rooms_route FOREIGN KEY (route_version_id, route_id)
        REFERENCES route_versions (route_version_id, route_id),
    CONSTRAINT ck_rooms_catalog CHECK (vehicle_catalog_revision > 0)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_bin;

CREATE TABLE room_members (
    room_id BIGINT UNSIGNED NOT NULL,
    user_id BIGINT UNSIGNED NOT NULL,
    member_role ENUM('driver', 'dispatcher') NOT NULL DEFAULT 'driver',
    session_epoch BIGINT UNSIGNED NOT NULL DEFAULT 0,
    last_joined_at DATETIME(3) NULL,
    PRIMARY KEY (room_id, user_id),
    KEY ix_members_user (user_id, room_id),
    CONSTRAINT fk_members_room FOREIGN KEY (room_id) REFERENCES rooms (room_id),
    CONSTRAINT fk_members_user FOREIGN KEY (user_id) REFERENCES users (user_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_bin;

CREATE TABLE route_devices (
    route_version_id BIGINT UNSIGNED NOT NULL,
    device_kind ENUM('signal', 'junction') NOT NULL,
    device_id INT UNSIGNED NOT NULL,
    source_guid CHAR(32) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
    display_number VARCHAR(128) NULL,
    PRIMARY KEY (route_version_id, device_kind, device_id),
    UNIQUE KEY uq_device_guid (route_version_id, device_kind, source_guid),
    CONSTRAINT fk_devices_route FOREIGN KEY (route_version_id) REFERENCES route_versions (route_version_id),
    CONSTRAINT ck_device_id CHECK (device_id > 0),
    CONSTRAINT ck_device_guid CHECK (
        REGEXP_LIKE(source_guid, '^[0-9A-F]{32}$', 'c') AND source_guid <> '00000000000000000000000000000000'
    )
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_bin;

CREATE TABLE route_device_values (
    route_version_id BIGINT UNSIGNED NOT NULL,
    device_kind ENUM('signal', 'junction') NOT NULL,
    device_id INT UNSIGNED NOT NULL,
    value_code VARCHAR(64) NOT NULL,
    is_initial BOOLEAN NOT NULL DEFAULT FALSE,
    initial_device_id INT UNSIGNED GENERATED ALWAYS AS (IF(is_initial, device_id, NULL)) VIRTUAL,
    PRIMARY KEY (route_version_id, device_kind, device_id, value_code),
    UNIQUE KEY uq_device_initial (route_version_id, device_kind, initial_device_id),
    CONSTRAINT fk_values_device FOREIGN KEY (route_version_id, device_kind, device_id)
        REFERENCES route_devices (route_version_id, device_kind, device_id),
    CONSTRAINT ck_device_initial CHECK (is_initial IN (0, 1)),
    CONSTRAINT ck_device_value CHECK (CHAR_LENGTH(TRIM(value_code)) > 0 AND value_code = TRIM(value_code))
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_bin;

CREATE TABLE room_devices (
    room_id BIGINT UNSIGNED NOT NULL,
    route_version_id BIGINT UNSIGNED NOT NULL,
    device_kind ENUM('signal', 'junction') NOT NULL,
    device_id INT UNSIGNED NOT NULL,
    value_code VARCHAR(64) NULL,
    changed_seq BIGINT UNSIGNED NOT NULL DEFAULT 0,
    updated_at DATETIME(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3) ON UPDATE CURRENT_TIMESTAMP(3),
    PRIMARY KEY (room_id, device_kind, device_id),
    CONSTRAINT fk_state_room_route FOREIGN KEY (room_id, route_version_id)
        REFERENCES rooms (room_id, route_version_id),
    CONSTRAINT fk_state_device FOREIGN KEY (route_version_id, device_kind, device_id)
        REFERENCES route_devices (route_version_id, device_kind, device_id),
    CONSTRAINT fk_state_value FOREIGN KEY (route_version_id, device_kind, device_id, value_code)
        REFERENCES route_device_values (route_version_id, device_kind, device_id, value_code)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_bin;

CREATE TABLE room_events (
    room_id BIGINT UNSIGNED NOT NULL,
    room_seq BIGINT UNSIGNED NOT NULL,
    actor_user_id BIGINT UNSIGNED NULL,
    request_id CHAR(36) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
    event_type ENUM('device.changed', 'train.claimed', 'train.released') NOT NULL,
    payload JSON NOT NULL,
    occurred_at DATETIME(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
    PRIMARY KEY (room_id, room_seq),
    UNIQUE KEY uq_room_request (room_id, request_id),
    CONSTRAINT fk_events_room FOREIGN KEY (room_id) REFERENCES rooms (room_id),
    CONSTRAINT fk_events_actor FOREIGN KEY (room_id, actor_user_id) REFERENCES room_members (room_id, user_id),
    CONSTRAINT ck_events_seq CHECK (room_seq > 0),
    CONSTRAINT ck_events_request CHECK (
        IS_UUID(request_id) AND CHAR_LENGTH(request_id) = 36 AND request_id = LOWER(request_id)
    ),
    CONSTRAINT ck_events_payload CHECK (JSON_TYPE(payload) = 'OBJECT')
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_bin;

CREATE TABLE trains (
    train_id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
    room_id BIGINT UNSIGNED NOT NULL,
    owner_user_id BIGINT UNSIGNED NOT NULL,
    spawn_id CHAR(36) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
    seat_car_index TINYINT UNSIGNED NOT NULL,
    formation JSON NOT NULL,
    claimed_seq BIGINT UNSIGNED NOT NULL,
    claimed_at DATETIME(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
    released_seq BIGINT UNSIGNED NULL,
    released_at DATETIME(3) NULL,
    release_reason ENUM('despawn', 'world_change', 'timeout', 'room_closed') NULL,
    active_owner_id BIGINT UNSIGNED GENERATED ALWAYS AS (
        CASE WHEN released_at IS NULL THEN owner_user_id END
    ) STORED,
    pose_epoch BIGINT UNSIGNED NOT NULL,
    pose_seq BIGINT UNSIGNED NOT NULL,
    pose_at DATETIME(3) NOT NULL,
    poses JSON NOT NULL,
    speed_mps DOUBLE NOT NULL,
    PRIMARY KEY (train_id),
    UNIQUE KEY uq_train_spawn (room_id, spawn_id),
    UNIQUE KEY uq_train_active_owner (room_id, active_owner_id),
    UNIQUE KEY uq_train_owner (room_id, owner_user_id, train_id),
    KEY ix_trains_room_active (room_id, released_at, train_id),
    CONSTRAINT fk_trains_owner FOREIGN KEY (room_id, owner_user_id) REFERENCES room_members (room_id, user_id),
    CONSTRAINT ck_train_spawn CHECK (IS_UUID(spawn_id) AND CHAR_LENGTH(spawn_id) = 36 AND spawn_id = LOWER(spawn_id)),
    CONSTRAINT ck_train_formation CHECK (JSON_SCHEMA_VALID(
        '{"type":"array","minItems":1,"maxItems":32,"items":{"type":"object",
          "required":["vehicleId","reverse"],"additionalProperties":false,"properties":{
          "vehicleId":{"type":"integer","minimum":1,"maximum":4294967295},"reverse":{"type":"boolean"},
          "liveryId":{"type":"integer","minimum":1,"maximum":4294967295}}}}', formation
    ) AND seat_car_index BETWEEN 1 AND JSON_LENGTH(formation)),
    CONSTRAINT ck_train_pose CHECK (pose_epoch > 0 AND pose_seq > 0 AND JSON_LENGTH(poses) = JSON_LENGTH(formation)
        AND JSON_SCHEMA_VALID('{"type":"array","items":{"type":"array","minItems":6,"maxItems":6,
            "items":{"type":"number"}}}', poses)),
    CONSTRAINT ck_train_lifetime CHECK (claimed_seq > 0 AND (
        (released_at IS NULL AND released_seq IS NULL AND release_reason IS NULL) OR
        (released_at IS NOT NULL AND released_seq IS NOT NULL AND release_reason IS NOT NULL
            AND released_seq > claimed_seq AND released_at >= claimed_at)
    ))
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_bin;

CREATE TABLE positions (
    room_id BIGINT UNSIGNED NOT NULL,
    user_id BIGINT UNSIGNED NOT NULL,
    sampled_at DATETIME(3) NOT NULL,
    session_epoch BIGINT UNSIGNED NOT NULL,
    frame_seq BIGINT UNSIGNED NOT NULL,
    activity ENUM('walking', 'driving') NOT NULL,
    cab_train_id BIGINT UNSIGNED NULL,
    x_cm DOUBLE NOT NULL,
    y_cm DOUBLE NOT NULL,
    z_cm DOUBLE NOT NULL,
    yaw_deg FLOAT NOT NULL,
    speed_mps DOUBLE NOT NULL,
    PRIMARY KEY (room_id, user_id, sampled_at),
    KEY ix_positions_room_time (room_id, sampled_at),
    KEY ix_positions_retention (sampled_at),
    CONSTRAINT fk_positions_member FOREIGN KEY (room_id, user_id) REFERENCES room_members (room_id, user_id),
    CONSTRAINT fk_positions_cab FOREIGN KEY (room_id, user_id, cab_train_id)
        REFERENCES trains (room_id, owner_user_id, train_id),
    CONSTRAINT ck_positions_source CHECK (session_epoch > 0 AND frame_seq > 0),
    CONSTRAINT ck_positions_activity CHECK (
        (activity = 'walking' AND cab_train_id IS NULL) OR (activity = 'driving' AND cab_train_id IS NOT NULL)
    )
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_bin;
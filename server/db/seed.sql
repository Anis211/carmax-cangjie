create function pg_temp.at_day(days integer, hm text) returns timestamptz language sql as $$
    select ((now() at time zone 'Asia/Almaty')::date + days + hm::time) at time zone 'Asia/Almaty'
$$;
create function pg_temp.local_hm(minutes_from_now integer) returns text language sql as $$
    select to_char(now() at time zone 'Asia/Almaty' + make_interval(mins => minutes_from_now), 'HH24:MI')
$$;
create function pg_temp.ago(minutes integer) returns timestamptz language sql as $$
    select now() - make_interval(mins => minutes)
$$;

insert into workers (id, worker_id, name, phone, speciality, total_earned) values
    (1, 'demo-w1', 'Ерлан Мастеров', '+77015550101', 'Двигатель и диагностика', 412000),
    (2, 'demo-w2', 'Асхат Тлеуов', '+77015550102', 'Тормозные системы', 268500),
    (3, 'demo-w3', 'Виктор Пак', '+77015550103', 'Подвеска и ходовая часть', 190000);

insert into users (id, phone, name, email, is_verified, chat_source, chat_external_id,
                   first_visit, last_visit, total_spent, total_visits) values
    (1, '+77011000001', 'Айгүл Смагулова', 'aigul@example.kz', true, 'telegram', 'demo-c1',
        now() - interval '240 days', now() - interval '34 days', 342000, 6),
    (2, '+77011000002', 'Дмитрий Ким', 'd.kim@example.kz', true, 'telegram', 'demo-c2',
        now() - interval '240 days', now() - interval '12 days', 156000, 3),
    (3, '+77011000003', 'Мария Александровна Ивановская-Петропавловская', 'maria.i@example.kz', true,
        'telegram', 'demo-c3', now() - interval '240 days', now() - interval '12 days', 88000, 2),
    (4, '+77011000004', 'Нурлан Абдиров', 'nurlan.a@example.kz', true, 'telegram', 'demo-c4',
        now() - interval '240 days', now() - interval '5 days', 617500, 9),
    (5, '+77011000005', 'Алия Жумабаева', null, true, 'telegram', 'demo-c5',
        now() - interval '240 days', now() - interval '12 days', 47000, 2),
    (6, '+77011000006', 'Сергей Тен', null, true, 'telegram', 'demo-c6', now(), now(), 0, 1);

insert into cars (id, user_id, vin, make, model, color, license_plate, engine, transmission,
                  drive_type, fuel_type, year, mileage) values
    (1, 1, 'JT2BF22K1W0123456', 'Toyota', 'Camry', 'Белый', '123ABC02', '2.5L', 'Автомат', 'Передний', 'Бензин', 2019, 118400),
    (2, 2, 'KMHJ3815AKU887701', 'Hyundai', 'Tucson', 'Серый', '456DEF02', '2.0L', 'Автомат', 'Полный', 'Бензин', 2021, 61200),
    (3, 3, 'KNAPB81ABJ7654321', 'Kia', 'Sportage', null, '789GHI02', null, 'Автомат', null, 'Бензин', 2018, 143700),
    (4, 4, 'JTJBM7FX5K5099887', 'Lexus', 'RX350', 'Чёрный', '012JKL02', '3.5L', 'Автомат', 'Полный', 'Бензин', 2020, 74300),
    (5, 5, 'WVWZZZ6RZHY223344', 'Volkswagen', 'Polo', 'Красный', '345MNO02', '1.6L', 'Автомат', null, 'Бензин', 2017, 96800),
    (6, 6, 'JA4J4UA84NZ667788', 'Mitsubishi', 'Outlander', 'Синий', '678PQR02', '2.5L', 'Автомат', 'Полный', 'Бензин', 2022, 31500);

insert into reservations (id, reservation_id, date, start_time, end_time, client_id, client_phone, client_name,
                          client_email, client_car_vin, client_car_make, client_car_model, client_car_year,
                          client_car_color, client_car_license_plate, status, notes)
select r.id, r.reservation_id, r.date, r.start_time, r.end_time, u.id, u.phone, u.name, u.email,
       c.vin, c.make, c.model, c.year, c.color, c.license_plate, r.status, r.notes
from (values
    (1, 'DEMO-C1-TODAY', pg_temp.at_day(0, '12:00'), pg_temp.local_hm(-50), pg_temp.local_hm(70), 1,
        'in-progress', array['Клиент просил проверить тормоза', 'Оставил запасной ключ']),
    (2, 'DEMO-C2-OVERDUE', pg_temp.at_day(0, '12:00'), pg_temp.local_hm(-135), null, 2,
        'scheduled', array['Не дозвонились — перезвонить']),
    (3, 'DEMO-C3-FUTURE', pg_temp.at_day(0, '12:00'), pg_temp.local_hm(165), null, 3,
        'scheduled', array['Цвет кузова уточнить при приёмке']),
    (4, 'DEMO-C4-DONE', pg_temp.at_day(0, '12:00'), pg_temp.local_hm(-260), pg_temp.local_hm(-95), 4,
        'completed', array['Постоянный клиент', 'Оплата картой']),
    (5, 'DEMO-C5-CANCELLED', pg_temp.at_day(0, '12:00'), pg_temp.local_hm(-300), null, 5,
        'cancelled', array['Клиент перенёс на следующую неделю']),
    (6, 'DEMO-C5-TOMORROW', pg_temp.at_day(1, '12:00'), '10:30', null, 5, 'scheduled', array[]::text[]),
    (7, 'DEMO-C1-PAST', pg_temp.at_day(-1, '10:00'), '10:00', '12:30', 1,
        'completed', array['Гарантия на работу 6 месяцев'])
) as r (id, reservation_id, date, start_time, end_time, user_id, status, notes)
join users u on u.id = r.user_id
join cars c on c.user_id = u.id;

insert into reservation_repair_works (id, reservation_id, work_id, service_type, description, status, cost,
                                      cost_status, assigned_worker_id, notes) values
    (1, 1, 'DEMO-C1-W1', 'Замена тормозных колодок', 'Передние и задние колодки, проверка дисков',
        'in-progress', 45000, 'estimated', 2, '{}'),
    (2, 1, 'DEMO-C1-W2', 'Диагностика двигателя', 'Проверка ошибок по OBD, компрессия',
        'completed', 12000, 'final', 1, '{}'),
    (3, 2, 'DEMO-C2-W1', 'Замена масла и фильтров', 'Масло 5W-30, масляный и воздушный фильтр',
        'appointed', 21000, 'estimated', 3, '{}'),
    (4, 3, 'DEMO-C3-W1', 'Ремонт подвески', 'Стуки спереди, диагностика и замена стоек',
        'appointed', 0, 'pending', 3, array['Стоимость после дефектовки']),
    (5, 3, 'DEMO-C3-W2', 'Развал-схождение', 'После замены стоек', 'appointed', 15000, 'estimated', 3, '{}'),
    (6, 4, 'DEMO-C4-W1', 'ТО-60000', 'Полное регламентное обслуживание', 'completed', 128000, 'final', 1, '{}'),
    (7, 5, 'DEMO-C5-W1', 'Замена ремня ГРМ', 'Ремень, ролики, помпа', 'appointed', 68000, 'estimated', 1, '{}'),
    (8, 6, 'DEMO-C5-W2', 'Замена ремня ГРМ', 'Перенесено с сегодняшнего дня', 'appointed', 68000, 'estimated', 1, '{}'),
    (9, 7, 'DEMO-C1-W0', 'Замена свечей зажигания', 'Комплект 4 шт., проверка катушек',
        'completed', 26000, 'final', 1, '{}');

insert into reservation_repair_items (reservation_repair_work_id, item_id, name, part_number, quantity, unit_price,
                                      total_price, price_status, purchase_date, arrival_date, status) values
    (1, 'DEMO-C1-I1', 'Колодки тормозные передние', '04465-33471', 1, 18500, 18500, 'estimated',
        now() - interval '3 days', now() - interval '1 day', 'received'),
    (1, 'DEMO-C1-I2', 'Диск тормозной передний', '43512-33130', 2, 22000, 44000, 'estimated', null, null, 'ordered'),
    (3, 'DEMO-C2-I1', 'Фильтр масляный', '26300-35505', 1, 3200, 3200, 'estimated', null, null, 'received'),
    (4, 'DEMO-C3-I1', 'Стойка амортизатора передняя', '54650-D3000', 2, 0, 0, 'pending', null, null, 'pending'),
    (6, 'DEMO-C4-I1', 'Комплект ТО', '04152-YZZA1', 1, 46000, 46000, 'final',
        now() - interval '6 days', now() - interval '2 days', 'installed'),
    (9, 'DEMO-C1-I0', 'Свеча зажигания', '90919-01253', 4, 4200, 16800, 'final',
        now() - interval '9 days', now() - interval '4 days', 'installed');

insert into calendar_slots (date, worker_id, worker_speciality, time_period_from, time_period_to, reservation_id)
select (r.date at time zone 'Asia/Almaty')::date, w.id, w.speciality,
       ((r.date at time zone 'Asia/Almaty')::date + r.start_time::time) at time zone 'Asia/Almaty',
       ((r.date at time zone 'Asia/Almaty')::date + r.end_time::time) at time zone 'Asia/Almaty',
       r.id
from reservation_repair_works rw
join reservations r on r.id = rw.reservation_id
join workers w on w.id = rw.assigned_worker_id
where r.status <> 'cancelled';

insert into part_orders (id, user_id, reservation_id, order_id, purchase_date) values
    (1, 1, 1, 'DEMO-PO-1', now() - interval '3 days'),
    (2, 4, 4, 'DEMO-PO-2', now() - interval '6 days'),
    (3, 2, null, 'DEMO-PO-3', now() - interval '1 day'),
    (4, 3, null, 'DEMO-PO-4', null);

insert into part_order_items (id, part_order_id, part_id, name, brand, article, quantity, price, source,
                              arrival_date, status) values
    (1, 1, 'DEMO-PO-1-A', 'Колодки тормозные передние', 'TOYOTA', '04465-33471', 1, 18500, 'rossko',
        now() - interval '1 day', 'received'),
    (2, 1, 'DEMO-PO-1-B', 'Диск тормозной передний', 'BREMBO', '09.A532.11', 2, 22000, 'rossko', null, 'ordered'),
    (3, 2, 'DEMO-PO-2-A', 'Комплект ТО-60000', 'LEXUS', '04152-YZZA1', 1, 46000, 'shatem',
        now() - interval '2 days', 'installed'),
    (4, 2, 'DEMO-PO-2-B', 'Фильтр салонный угольный', 'MANN', 'CUK-2939', 1, 9800, 'shatem',
        now() - interval '2 days', 'installed'),
    (5, 3, 'DEMO-PO-3-A', 'Фильтр масляный', 'HYUNDAI', '26300-35505', 1, 3200, 'rossko', now(), 'received'),
    (6, 3, 'DEMO-PO-3-B', 'Масло моторное 5W-30 4л', 'SHELL', '550046387', 1, 17800, 'manual', null, 'pending'),
    (7, 4, 'DEMO-PO-4-A', 'Стойка амортизатора передняя', 'KYB', '334839', 2, 31500, 'rossko', null, 'pending');

update part_orders set repair_discount_percent = 5 where id = 1;
update part_order_items set vendor_price = 15800 where id = 1;
update part_order_items set vendor_price = 19200, reference_price = 23100 where id = 2;
update reservations set client_discount_percent = 5 where id = 7;

insert into live_sessions (id, user_id, reservation_id, car_id, source, assigned_worker_id, status,
                           created_at, updated_at, ended_at) values
    (1, 1, 1, 1, 'booking', 2, 'active', pg_temp.ago(50), pg_temp.ago(50), null),
    (2, 6, null, 6, 'walk_in', 3, 'active', pg_temp.ago(18), pg_temp.ago(18), null),
    (3, 4, 4, 4, 'booking', 1, 'ended', pg_temp.ago(260), pg_temp.ago(95), pg_temp.ago(95));

insert into session_events (id, session_id, direction, type, payload, created_at) values
    (1, 1, 'system', 'session_started', '{"source": "booking", "reservationId": 1}', pg_temp.ago(50)),
    (2, 1, 'system', 'worker_assigned', '{"workerId": 2, "workerName": "Асхат Тлеуов"}', pg_temp.ago(49)),
    (3, 1, 'client', 'text', '{"text": "Здравствуйте! Машину оставила, ключи у администратора."}', pg_temp.ago(47)),
    (4, 1, 'admin', 'text', '{"text": "Приняли, начинаем диагностику. Сообщим по стоимости."}', pg_temp.ago(45)),
    (5, 1, 'admin', 'admin_note', '{"text": "Внутренняя заметка: диски под замену, сообщить клиенту."}', pg_temp.ago(40)),
    (6, 1, 'system', 'parts_proposal_sent', '{"itemCount": 3}', pg_temp.ago(35)),
    (7, 1, 'system', 'part_analogs_sent', '{"itemId": 2, "partName": "Диск тормозной передний", "offerCount": 3}', pg_temp.ago(20)),
    (8, 1, 'client', 'part_analog_selected', '{"itemId": 3, "partName": "Датчик износа колодок"}', pg_temp.ago(12)),
    (9, 1, 'client', 'text', '{"text": "По дискам подумаю, перезвоните пожалуйста."}', pg_temp.ago(6)),
    (10, 2, 'system', 'session_started', '{"source": "walk_in"}', pg_temp.ago(18)),
    (11, 2, 'system', 'worker_assigned', '{"workerId": 3, "workerName": "Виктор Пак"}', pg_temp.ago(17)),
    (12, 2, 'client', 'text', '{"text": "Приехал без записи, стучит спереди справа."}', pg_temp.ago(16)),
    (13, 2, 'admin', 'admin_note', '{"text": "Осмотр на подъёмнике: люфт ступичного подшипника."}', pg_temp.ago(9)),
    (14, 3, 'system', 'session_started', '{"source": "booking", "reservationId": 4}', pg_temp.ago(260)),
    (15, 3, 'system', 'worker_assigned', '{"workerId": 1, "workerName": "Ерлан Мастеров"}', pg_temp.ago(259)),
    (16, 3, 'client', 'text', '{"text": "Добрый день, подъеду к 10:00."}', pg_temp.ago(255)),
    (17, 3, 'admin', 'repair_work_logged',
        '{"workId": "DEMO-C4-W1", "serviceType": "ТО-60000", "cost": 128000, "workerId": 1, "changedPartCount": 2}',
        pg_temp.ago(120)),
    (18, 3, 'system', 'repair_work_notified', '{"workId": "DEMO-C4-W1", "runningTotal": 128000}', pg_temp.ago(118));

update live_sessions set last_admin_read_event_id = 4 where id = 1;
update live_sessions set last_admin_read_event_id = 18 where id = 3;

insert into session_parts (session_id, local_item_id, part_name, quantity, status, offers, selected_offer_rank,
                           created_at, updated_at) values
    (1, 'p1', 'Колодки тормозные передние', 1, 'pending', '[]', null, pg_temp.ago(35), pg_temp.ago(35)),
    (1, 'p2', 'Диск тормозной передний', 2, 'analogs_offered', '[
        {"rank": 1, "brand": "BREMBO", "article": "09.A532.11", "name": "Диск тормозной передний вентилируемый",
         "source": "rossko", "price": 22000, "delivery_label": "1-2 дня", "stock": 4, "warehouse": "Алматы"},
        {"rank": 2, "brand": "TRW", "article": "DF4381", "name": "Диск тормозной передний",
         "source": "rossko", "price": 18400, "delivery_label": "2-3 дня", "stock": 12, "warehouse": "Астана"},
        {"rank": 3, "brand": "NIBK", "article": "RN1284", "name": "Диск тормозной передний",
         "source": "shatem", "price": 15900, "delivery_label": "3-5 дней", "stock": 2, "warehouse": "Астана"}
    ]', null, pg_temp.ago(35), pg_temp.ago(20)),
    (1, 'p3', 'Датчик износа колодок', 1, 'client_picked', '[
        {"rank": 1, "brand": "DENSO", "article": "DSN-2210", "name": "Датчик износа тормозных колодок",
         "source": "rossko", "price": 7400, "delivery_label": "1-2 дня", "stock": 7, "warehouse": "Алматы"}
    ]', 1, pg_temp.ago(35), pg_temp.ago(12)),
    (2, 'w1', 'Ступичный подшипник передний', 1, 'draft', '[]', null, pg_temp.ago(8), pg_temp.ago(4)),
    (2, 'w2', 'Гайка ступицы', 1, 'draft', '[]', null, pg_temp.ago(8), pg_temp.ago(4));

insert into catalog_parts (id, category, unit, name, brand, article, price, description) values
    (1, 'Двигатель', 'Зажигание', 'Свеча зажигания', 'DENSO', '90919-01253', 4200, 'Иридиевая свеча, ресурс до 60 000 км.'),
    (2, 'Двигатель', 'Зажигание', 'Катушка зажигания', 'DENSO', '90919-02258', 21500, 'Индивидуальная катушка для 2.5L.'),
    (3, 'Двигатель', 'ГРМ', 'Ремень ГРМ', 'GATES', '5650XS', 18900, 'Зубчатый ремень, замена каждые 60 000–90 000 км.'),
    (4, 'Двигатель', 'ГРМ', 'Ролик натяжителя', 'INA', '531 0548 10', 14200, 'Натяжной ролик ремня ГРМ.'),
    (5, 'Двигатель', 'Смазка', 'Масло моторное 5W-30, 4 л', 'TOYOTA', '08880-83388', 24800, 'Синтетическое масло, допуск API SP.'),
    (6, 'Фильтры', 'Двигатель', 'Фильтр масляный', 'TOYOTA', '04152-YZZA6', 3900, 'Сменный элемент масляного фильтра.'),
    (7, 'Фильтры', 'Двигатель', 'Фильтр воздушный', 'MANN', 'C 26 003', 6700, 'Воздушный фильтр двигателя.'),
    (8, 'Фильтры', 'Салон', 'Фильтр салонный угольный', 'BOSCH', '1 987 435 548', 7200, 'Угольный фильтр, задерживает запахи.'),
    (9, 'Тормоза', 'Передняя ось', 'Колодки тормозные передние', 'TOYOTA', '04465-33471', 18500, 'Комплект на ось, с датчиком износа.'),
    (10, 'Тормоза', 'Передняя ось', 'Диск тормозной передний', 'BREMBO', '09.A532.11', 22000, 'Вентилируемый диск, цена за 1 шт.'),
    (11, 'Тормоза', 'Задняя ось', 'Колодки тормозные задние', 'TRW', 'GDB3425', 14600, 'Комплект на заднюю ось.'),
    (12, 'Тормоза', 'Задняя ось', 'Датчик износа колодок', 'DENSO', 'DSN-2210', 7400, 'Электронный датчик износа.'),
    (13, 'Подвеска', 'Передняя', 'Амортизатор передний', 'KYB', '339025', 46500, 'Газомасляный амортизатор, цена за 1 шт.'),
    (14, 'Подвеска', 'Передняя', 'Ступичный подшипник передний', 'SKF', 'VKBA 3925', 28700, 'Подшипник в сборе со ступицей.'),
    (15, 'Подвеска', 'Задняя', 'Стойка стабилизатора задняя', 'LEMFORDER', '39462 01', 8900, 'Тяга стабилизатора.'),
    (16, 'Электрика', 'Питание', 'Аккумулятор 70 Ач', 'VARTA', '570 901 076', 62000, 'AGM, пусковой ток 760 А.'),
    (17, 'Электрика', 'Освещение', 'Лампа фары H11', 'OSRAM', '64211NL', 5400, 'Комплект 2 шт., +150% света.');

insert into notifications (user_id, entity_type, entity_id, status, title, body, tab, dedupe_key, created_at) values
    (1, 'part_order', 1, 'received', 'Запчасть поступила', 'Колодки тормозные передние уже на складе.', 'parts',
        'part_order_item:1:received', now() - interval '1 day'),
    (1, 'live_session', 1, 'active', 'Машина в работе', 'Toyota Camry принята в ремонт.', 'repairs',
        'live_session:1:active', pg_temp.ago(50)),
    (4, 'reservation', 4, 'completed', 'Ремонт завершён', 'Lexus RX350 готов к выдаче.', 'repairs',
        'reservation:4:completed', pg_temp.ago(95));

insert into chats (id, source, external_id) values (1, 'telegram', 'demo-c1');
insert into chat_messages (chat_id, text, role, created_at) values
    (1, 'Нужны тормозные колодки на мою Камри', 'user', now() - interval '4 days'),
    (1, 'Нашёл колодки TOYOTA 04465-33471 за 18 500 ₸. Оформить заказ?', 'assistant', now() - interval '4 days'),
    (1, 'Да, оформляйте', 'user', now() - interval '4 days');

do $$
declare table_name text;
begin
    foreach table_name in array array['users', 'cars', 'chats', 'chat_messages', 'workers', 'reservations',
        'reservation_repair_works', 'reservation_repair_items', 'calendar_slots', 'part_orders',
        'part_order_items', 'catalog_parts', 'live_sessions', 'session_events', 'session_parts', 'notifications'] loop
        execute format('select setval(pg_get_serial_sequence(%L, ''id''), coalesce(max(id), 0) + 1, false) from %I',
            table_name, table_name);
    end loop;
end
$$;

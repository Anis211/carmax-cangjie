package carmax_server.services

import std.collection.*
import std.convert.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.storage.*
import carmax_server.util.*

func bookedVisit(date: String): AttachableVisit {
    AttachableVisit(41, None, date, "14:30")
}

func seedAttachableOrder(db: Db, arrival: String, label: String): (Int64, Int64, Int64) {
    let userId = Int64.parse(db.query("insert into users (phone, name, is_verified, chat_source, chat_external_id) values ('+77015550101', " +
        "'Визит', true, 'website', 'visit-attach') " +
        "returning id::text", [])[0].getOrThrow())
    db.query("insert into cars (user_id, vin, make, model) values ($1::int, 'JTNBF3EK403055555', 'Toyota', 'Camry')",
        [userId.toString()])
    let reservationId = Int64.parse(db.query("insert into reservations (reservation_id, date, start_time, client_id, client_phone, " +
        "client_name, client_car_vin) values ('visit-attach', (now() + interval '3 days'), '10:00', $1::int, '+77015550101', " +
        "'Визит', 'JTNBF3EK403055555') returning id::text", [userId.toString()])[0].getOrThrow())
    let orderId = Int64.parse(db.query("insert into part_orders (user_id, order_id, purchase_date) values ($1::int, " +
        "'visit-attach-order', now()) returning id::text", [userId.toString()])[0].getOrThrow())
    db.query("insert into part_order_items (part_order_id, part_id, name, brand, article, quantity, price, source, arrival_date, " +
        "delivery_label, vin) values ($1::int, 'p1', 'Масляный фильтр', 'MANN', 'W712', 1, 4500, 'rossko', $2::timestamptz, $3, " +
        "'JTNBF3EK403055555')", [orderId.toString(), arrival, label])
    (userId, reservationId, orderId)
}

@Test
class VisitAttachTest {
    @TestCase
    func decidesWhetherPartsArriveInTimeForTheVisit(): Unit {
        @Expect(itemsReadyForVisit(bookedVisit("2026-09-10"), [AttachItem("Фильтр", "2026-09-08", "Астана"),
            AttachItem("Колодки", "2026-09-10", "Астана")], "2026-09-05"), true)
        @Expect(itemsReadyForVisit(bookedVisit("2026-09-10"), [AttachItem("Фильтр", "2026-09-09", "Алматы")], "2026-09-05"), true)
        @Expect(itemsReadyForVisit(bookedVisit("2026-09-10"), [AttachItem("Фильтр", "2026-09-10", "Алматы")], "2026-09-05"), false)
        @Expect(itemsReadyForVisit(bookedVisit("2026-09-10"), [AttachItem("Фильтр", "", "Алматы")], "2026-09-05"), false)
        @Expect(itemsReadyForVisit(bookedVisit("2026-09-10"), [AttachItem("Амортизатор", "2026-09-12", "Алматы"),
            AttachItem("Фильтр", "2026-09-06", "Астана")], "2026-09-05"), false)
        let session = AttachableVisit(41, Some(7), "2030-01-01", "14:30")
        @Expect(itemsReadyForVisit(session, [AttachItem("Фильтр", "2026-09-06", "Астана")], "2026-09-05"), false)
        @Expect(itemsReadyForVisit(session, [AttachItem("Фильтр", "2026-09-05", "Астана")], "2026-09-05"), true)
    }

    @TestCase
    func wordsTheProposalWithoutSupplierDetails(): Unit {
        let single = visitAttachProposal(bookedVisit("2026-09-05"), [AttachItem("Масляный фильтр", "2026-09-04", "Астана")])
        @Expect(single, "Деталь «Масляный фильтр» доступна в Астане. Визит записан на 5 сентября в 14:30. Поставить её в тот " +
            "же визит? Ответьте «да» или «нет».")
        let several = visitAttachProposal(bookedVisit("2026-09-10"), [AttachItem("Фильтр", "2026-09-08", "Алматы"),
            AttachItem("Колодки", "2026-09-09", "Караганда")])
        @Expect(several.contains("«Фильтр» — к 8 сентября; «Колодки» — к 9 сентября"), true)
        @Expect(several.contains("Поставить их в тот же визит?"), true)
        let live = visitAttachProposal(AttachableVisit(41, Some(7), "2030-01-01", "14:30"), [AttachItem("Фильтр", "", "Астана")])
        @Expect(live.contains("Автомобиль сейчас в сервисе."), true)
        @Expect(live.contains("14:30"), false)
    }

    @TestCase
    func offersTheBookedVisitAndAttachesTheOrderOnYes(): Unit {
        let db = freshOrderDb()
        let (userId, reservationId, orderId) = seedAttachableOrder(db, "2026-01-01T09:00:00+05:00", "Астана")
        let offer = offerVisitAttachment(db, userId, orderId).getOrThrow()
        @Expect(offer.tag, "[SYSTEM_META: visit_attach=\"${orderId}:${reservationId}:0\"]")
        @Expect(offer.proposal.contains("Деталь «Масляный фильтр» доступна в Астане."), true)
        @Expect(settleVisitAttachReply(db, None, Some(userId), "Заказ оформлен.\n${offer.tag}", "что?"), None<String>)
        @Expect(settleVisitAttachReply(db, None, Some(userId), offer.tag, "нет"), Some(VISIT_ATTACH_DECLINED))
        @Expect(settleVisitAttachReply(db, None, Some(userId), offer.tag, "да").map { reply: String =>
            reply.startsWith("Готово") }, Some(true))
        @Expect(db.query("select reservation_id::text from part_orders where id = $1::int", [orderId.toString()])[0],
            Some(reservationId.toString()))
        @Expect(db.query("select w.description from reservation_repair_works w join reservation_repair_items i on " +
            "i.reservation_repair_work_id = w.id where w.reservation_id = $1::int", [reservationId.toString()])[0],
            Some("Установка: Масляный фильтр"))
        @Expect(attachOrderFromChat(db, userId, orderId, reservationId, None), "already_on_this_visit")
        db.close()
    }

    @TestCase
    func skipsTheOfferWhenThePartArrivesTooLate(): Unit {
        let db = freshOrderDb()
        let (userId, _, orderId) = seedAttachableOrder(db, "2099-01-01T09:00:00+05:00", "Алматы")
        @Expect(offerVisitAttachment(db, userId, orderId).isNone(), true)
        db.close()
    }
}

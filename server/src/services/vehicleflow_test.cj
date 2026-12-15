package carmax_server.services

import std.collection.*
import std.unittest.*
import std.unittest.testmacro.*

let SIGNED_IN = FlowContext(true)

func selectedNissan(): VehicleSelection {
    let selection = VehicleSelection()
    selection.kind = "car"
    selection.key = "car:1"
    selection.carId = 1
    selection.vin = "JN1TESY61U0000001"
    selection.make = "Nissan"
    selection.model = "Patrol"
    selection.label = "Nissan Patrol"
    selection
}

func focusCandidate(): ReferenceCar {
    let car = ReferenceCar()
    car.id = 9
    car.title = "Ford Focus"
    car.yearText = "2005"
    car.engine = "2.0"
    car.matchedYear = "confirmed"
    car.matchedEngine = "confirmed"
    car
}

func consentCardFor(text: String): FlowOutcome {
    let started = startRequest(text, VehicleSelection.none()).getOrThrow()
    var step = openRequest(started.state, started.mention, SIGNED_IN)
    step = reduceVehicle(step.state, Message("VIN нет", []), SIGNED_IN).getOrThrow()
    @Expect(step.effect.map { effect: FlowEffect => effect.kind } ?? "", "lookup_reference")
    reduceVehicle(step.state, ReferenceCandidates([focusCandidate()]), SIGNED_IN).getOrThrow()
}

func optionIds(outcome: FlowOutcome): String {
    String.join((outcome.reply?.options ?? []) |> map { option: FlowOption => option.id } |> collectArray, delimiter: ",")
}

@Test
class VehicleFlowTest {
    @TestCase
    func startsOnlyWhenTheSelectedCarDoesNotMatch(): Unit {
        @Expect(startRequest("колодки на ниссан патрол", selectedNissan()).isNone(), true)
        @Expect(startRequest("колодки", selectedNissan()).isNone(), true)
        let started = startRequest("колодки на форд фокус", selectedNissan()).getOrThrow()
        let first = openRequest(started.state, started.mention, SIGNED_IN)
        @Expect((first.reply?.text ?? "").contains("а в гараже выбран Nissan Patrol"), true)
        @Expect(first.effect.isNone(), true)
    }

    @TestCase
    func searchesOnlyAfterConsent(): Unit {
        let card = consentCardFor("колодки на ford focus 2005 2.0")
        @Expect(card.effect.isNone(), true)
        @Expect(optionIds(card), "${OPTION_CONSENT_YES},${OPTION_CONSENT_NO},${OPTION_REAL_VIN}")
        let unrelated = reduceVehicle(card.state, Message("а доставка сколько?", []), SIGNED_IN).getOrThrow()
        @Expect(unrelated.effect.isNone(), true)
        @Expect(unrelated.state.consented, false)
        let declined = reduceVehicle(card.state, Choice(OPTION_CONSENT_NO), SIGNED_IN).getOrThrow()
        @Expect(declined.effect.isNone(), true)
        @Expect(declined.state.parts.size, card.state.parts.size)
    }

    @TestCase
    func tiesConsentToTheReferenceAlone(): Unit {
        let card = consentCardFor("колодки на ford focus 2005 2.0")
        let refined = reduceVehicle(card.state, Message("передние", []), SIGNED_IN).getOrThrow()
        @Expect((refined.reply?.text ?? "").contains("Найден справочный автомобиль"), true)
        @Expect(consentKeyOf(refined.state), consentKeyOf(card.state))
        let samePending = refined.state.copy()
        samePending.pending = card.state.pending
        @Expect(reduceVehicle(samePending, Choice(OPTION_CONSENT_YES), SIGNED_IN).isSome(), true)
        let otherCar = samePending.copy()
        let other = focusCandidate()
        other.id = 999
        otherCar.reference = other
        @Expect(reduceVehicle(otherCar, Choice(OPTION_CONSENT_YES), SIGNED_IN).isNone(), true)
    }

    @TestCase
    func answersASecondMissForTheSameCarWithoutLookingAgain(): Unit {
        let started = startRequest("колодки на ford focus 2005 2.0", VehicleSelection.none()).getOrThrow()
        var step = openRequest(started.state, started.mention, SIGNED_IN)
        step = reduceVehicle(step.state, Message("VIN нет", []), SIGNED_IN).getOrThrow()
        let missed = reduceVehicle(step.state, ReferenceCandidates([]), SIGNED_IN).getOrThrow()
        @Expect((missed.reply?.text ?? "").contains("В нашей базе нет похожего автомобиля"), true)
        let again = reduceVehicle(missed.state, Message("VIN нет", []), SIGNED_IN).getOrThrow()
        @Expect(again.effect.isNone(), true)
        @Expect((again.reply?.text ?? "").contains("Я уже проверил"), true)
    }

    @TestCase
    func neverRecordsAReferenceVinAsTheCustomers(): Unit {
        let card = consentCardFor("колодки на ford focus 2005 2.0")
        let garage = reduceVehicle(card.state, Choice(OPTION_CONSENT_YES), SIGNED_IN).getOrThrow()
        let searched = reduceVehicle(garage.state, Choice(OPTION_GARAGE_SKIP), SIGNED_IN).getOrThrow()
        let effect = searched.effect.getOrThrow()
        @Expect(effect.kind, "search")
        @Expect(effect.identificationSource, "reference")
        @Expect(searched.state.actualVin.isNone(), true)
    }

    @TestCase
    func ignoresAnObsoleteButton(): Unit {
        let card = consentCardFor("колодки на ford focus 2005 2.0")
        @Expect(reduceVehicle(card.state, Choice(OPTION_GARAGE_ADD), SIGNED_IN).isNone(), true)
        @Expect(reduceVehicle(card.state, Choice(OPTION_PHOTO_OK), SIGNED_IN).isNone(), true)
    }

    @TestCase
    func confirmsATypedVinBeforeUsingIt(): Unit {
        let started = startRequest("нужны колодки", VehicleSelection.none()).getOrThrow()
        let first = openRequest(started.state, started.mention, FlowContext(false))
        @Expect(optionIds(first), "${OPTION_ENTER_VIN},${OPTION_SEND_PHOTO},${OPTION_NO_VIN}")
        let resolving = reduceVehicle(first.state, Message("WF0BXXGCDB5000008", []), FlowContext(false)).getOrThrow()
        @Expect(resolving.effect.getOrThrow().kind, "resolve_vin")
        let found = VinResolution()
        found.recognized = true
        found.vin = "WF0BXXGCDB5000008"
        found.make = "Ford"
        found.model = "Focus"
        let searched = reduceVehicle(resolving.state, VinResolved(found), FlowContext(false)).getOrThrow()
        @Expect(searched.effect.getOrThrow().kind, "search")
        @Expect(searched.effect.getOrThrow().identificationSource, "customer_vin")
        @Expect(searched.state.actualVin.getOrThrow().vin, "WF0BXXGCDB5000008")
    }

    @TestCase
    func survivesAJsonRoundTrip(): Unit {
        let card = consentCardFor("передние колодки на ford focus 2005 2.0")
        let restored = VehicleState.fromJson(card.state.toJson())
        @Expect(restored.toJson().toString(), card.state.toJson().toString())
        @Expect(consentKeyOf(restored), consentKeyOf(card.state))
    }
}

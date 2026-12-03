@testable import SpeakAs

extension TypedDictationScenario {
    static let all: [Self] = [
        .init("Live car assignment survives the later named milk correction", .init(
            "Buy milk", .add(nil, "milk")
        ), .init(
            "Clean the car", .add(.task, "clean", "car")
        ), .init(
            "Actually make that light milk", .update("milk", requires: ["light milk"])
        ), .init(
            "What happened to cleaning the car"
        )),
        .init("Live charter observations keep each existing bullet", .init(
            "I see membership roles and responsibilities",
            .add(.fact, "membership", "roles", "responsibilities")
        ), .init(
            "I don't see the draft",
            .add(.fact, "don t", "draft")
        ), .init(
            "But I do see the resulting team charter",
            .add(.fact, "resulting team charter")
        ), .init(
            "I see"
        ), .init(
            "Responsibilities"
        ), .init(
            "And I see team roles and responsibilities",
            .add(.fact, "team roles and responsibilities")
        ), .init(
            "I see good use of task trackers",
            .add(.fact, "task trackers")
        ), .init(
            "And I see good use of trace cards",
            .add(.fact, "trace cards")
        )),
        .init("A full handover keeps details from the start, middle and end", .init(
            """
            Right, this is the handover for Saturday's community book sale. The east car park is reserved
            for people with accessibility permits until noon because the shuttle ramp needs that access
            lane. Other visitors can use the west car park. Rina should put the cash floats in numbered,
            sealed envelopes by 8 am and give them directly to the stall leads after they sign the register.
            If a stall lead is late, the float stays in the office safe because the front desk is shared.

            The children's reading will start at 10:30 in the courtyard, weather permitting. In heavy rain
            it moves to the upstairs meeting room, which has a lift and seats 35. Ben should send the final
            stock count to the charity coordinator by 4 pm on Sunday. Include separate totals for donated
            books and books returned to sellers, because only the donated books count towards the receipt.
            """,
            .add(.fact, "east car park", "accessibility|accessible|disability", "permits", "noon|midday|12 pm", "shuttle ramp"),
            .add(.fact, "west car park", "visitors"),
            .add(.task, "rina", "cash floats|floats", "numbered", "sealed envelopes", "8 am|eight am", "stall leads", "sign|signs|signing", "register"),
            .add(nil, "late", "float|floats", "office safe", "front desk", "shared"),
            .add(.fact, "reading", "10:30|ten thirty", "courtyard", "weather|rain"),
            .add(.fact, "heavy rain", "upstairs meeting room", "lift|elevator", "35|thirty five"),
            .add(.task, "ben", "stock count", "charity coordinator", "4 pm|four pm", "sunday", "donated books",
                 "returned|returns", "sellers", "receipt")
        )),
        .init("A maintenance window with a trigger, fallback and notification", .init(
            """
            Okay so we're taking the booking portal offline this Sunday from 6 to 8 am Brisbane time, but only
            if the overnight backup has finished successfully. If the backup fails, keep the portal online
            and defer maintenance until next Sunday. And Maya should email affected customers by Friday at noon,
            including the support phone number because they won't be able to open the help page during the outage.
            """,
            .add(.fact, "booking portal", "sunday", "6|six", "8|eight", "brisbane", "overnight", "backup", "successfully|succeeds|successful|complete"),
            .add(nil, "backup", "fails|failure|unsuccessful", "online", "next sunday"),
            .add(.task, "maya", "email", "customers", "friday", "noon|midday|12 pm", "support phone number", "help page", "outage|maintenance")
        )),
        .init("A delivery requirement with access details and a safety reason", .init(
            """
            Deliver the replacement projector to the library's east loading dock between nine and eleven
            on Tuesday. The driver needs to call reception twenty minutes before arrival because the dock
            gate stays locked. Keep the projector upright during transport so the lens mount doesn't shift.
            """,
            .add(nil, "projector", "library", "east loading dock", "nine|9", "eleven|11", "tuesday"),
            .add(nil, "driver", "call|phone", "reception", "twenty|20", "before arrival", "gate", "locked"),
            .add(nil, "projector", "upright", "transport|transit", "lens mount", "shift|movement|moving")
        )),
        .init("A long task with a reason given after the deadline", format: .tasks, .init(
            """
            Aisha should send the venue manager an accessibility map by 3 pm Thursday. The map needs to show
            the step-free entrance and the quiet room on level two. The manager needs it before printing the
            welcome packs, so send the map as a PDF. The front desk will also keep two paper copies.
            """,
            .add(.task, "aisha", "venue manager", "accessibility map", "3 pm|three pm", "thursday", "step free",
                 "quiet room", "level two|level 2", "welcome packs", "pdf"),
            .add(.fact, "front desk", "two|2", "paper copies|printed copies")
        )),
        .init("A policy with a threshold and a narrow exception", .init(
            """
            Standard orders qualify for free delivery at 120 dollars or more, except orders containing frozen
            goods. Frozen orders still incur a 15 dollar cold-chain fee because they need insulated packaging.
            Click and collect remains free at all stores.
            """,
            .add(.fact, "standard", "free delivery", "120|one hundred and twenty", "frozen", "except|excluding|unless|excludes"),
            .add(.fact, "frozen", "15|fifteen", "cold chain", "insulated packaging"),
            .add(.fact, "click and collect|click collect", "free", "all stores|every store")
        )),
        .init("A release decision with duration, threshold and rollback", format: .outline, .init(
            """
            We'll enable the new dashboard for five per cent of accounts for 48 hours. Expand the rollout
            only if the error rate stays below one per cent throughout that window. If the rate reaches one
            per cent, roll back to the old dashboard and tell the support team before restarting the rollout.
            """,
            .add(.fact, "new dashboard", "five|5", "accounts", "48|forty eight", "hours"),
            .add(nil, "expand|increase", "rollout", "below|under|less than", "one|1", "error rate", "throughout|48|forty eight|entire"),
            .add(nil, "roll back|rollback|revert", "old dashboard|previous dashboard", "one|1",
                 "support team", "before", "restart|restarting|resuming|resume")
        )),
        .init("A report with three distinct, detailed workstreams", format: .prose, .init(
            """
            For the July board pack, Eva should reconcile card payments against bank deposits by the fifth
            business day to catch settlement delays. Luca should list open supplier disputes with their amounts
            and owners in a separate appendix by Friday. Nia should send directors a read-only PDF by noon
            Monday after the finance lead approves the figures.
            """,
            .add(.task, "eva", "card payments", "bank deposits", "fifth|5th", "business day", "settlement delays"),
            .add(.task, "luca", "supplier disputes", "amounts", "owners", "appendix", "friday"),
            .add(.task, "nia", "directors", "read only", "pdf", "noon|midday|12 pm", "monday", "finance lead", "approves|approval")
        )),
        .init("A negative requirement and a separate retention rule", .init(
            "Guest accounts must never export CSV files because the export contains billing addresses. Admin exports must be retained for 90 days for audit purposes.",
            .add(.fact, "guest", "never|must not|cannot|prohibited|prevent|disable", "csv", "billing addresses"),
            .add(.fact, "admin", "export|exports", "90|ninety", "days", "audit")
        )),
        .init("A spoken false start followed by the intended quantity", .init(
            "Order twelve, sorry, twenty insulated crates for the Adelaide depot. They need reusable lids because the crates will go out on weekly deliveries.",
            .add(.fact, "20|twenty", "insulated crates", "adelaide depot", "reusable lids", "weekly deliveries",
                 excludes: ["12|twelve"])
        ), .init(
            "Make the insulated crate order thirty for Adelaide, with the same lid and delivery requirements.",
            .update("insulated crates", requires: ["30|thirty", "adelaide depot", "reusable lids", "weekly deliveries"],
                    excludes: ["12|twelve", "20|twenty"])
        )),
        .init("Another event on the same day stays put", seed: [
            .add(.fact, "The Brisbane induction is on Monday at 9 am in the training room."),
            .add(.fact, "The Perth induction is on Monday at 10 am in the meeting room."),
        ], .init(
            "Move the Brisbane induction to Wednesday. Same start time and room. Leave Perth where it is.",
            .update("brisbane", requires: ["brisbane", "induction", "wednesday", "9 am|nine am", "training room"], excludes: ["monday"])
        )),
        .init("Only the deadline changes on a task", seed: [
            .add(.task, "Jules should upload the signed contract to the staff portal by Thursday after Legal approves it."),
            .add(.task, "Morgan should archive the draft contract by Thursday."),
        ], format: .tasks, .init(
            "Give Jules until Monday for the signed contract. Legal still needs to approve it before the upload.",
            .update("jules", requires: ["jules", "signed contract", "staff portal", "monday", "legal", "approves|approval"], excludes: ["thursday"])
        )),
        .init("Owner handover followed by a deadline correction", seed: [
            .add(.task, "Dev should send the courier manifest by 3 pm Tuesday once the warehouse confirms carton counts."),
        ], .init(
            "Mara is taking over the courier manifest from Dev. Keep the deadline and the warehouse check.",
            .update("courier manifest", requires: ["mara", "3 pm|three pm", "tuesday", "warehouse", "carton counts"], excludes: ["dev"])
        ), .init(
            "Actually, the courier manifest needs to go out Wednesday afternoon.",
            .update("courier manifest", requires: ["mara", "wednesday afternoon", "warehouse", "carton counts"],
                    excludes: ["tuesday", "3 pm|three pm"])
        )),
        .init("A correction and new task in the same turn", seed: [
            .add(.fact, "The pilot starts with 25 accounts in Queensland and lasts two weeks."),
            .add(.fact, "The support desk opens at 8 am."),
        ], .init(
            "Start the Queensland pilot with 40 accounts instead. Also ask Joel to review the pilot support tickets each morning and flag any billing issue to Finance.",
            .update("pilot", requires: ["40|forty", "queensland", "two weeks|2 weeks"], excludes: ["25|twenty five"]),
            .add(.task, "joel", "support tickets", "each morning|every morning", "billing", "finance")
        )),
        .init("Explicit removal alongside an addition and a correction", seed: [
            .add(.fact, "Provide printed name badges."),
            .add(.fact, "The registration desk opens at 8 am beside the main entrance."),
            .add(.fact, "The cloakroom is next to the lifts."),
        ], .init(
            "Drop the printed name badges. Open the registration desk at 7 am instead. Ask Remy to put the attendee list beside the scanner before doors open.",
            .remove("name badges"),
            .update("registration desk", requires: ["registration desk", "7 am|seven am", "main entrance"], excludes: ["8 am|eight am"]),
            .add(.task, "remy", "attendee list", "scanner", "before doors open|before opening")
        )),
        .init("A discussion of removal leaves the requirement intact", seed: [
            .add(.fact, "The catalogue is available offline for field teams."),
        ], .init(
            "Um, someone suggested dropping offline access, but no decision was made. Leave the catalogue available offline for field teams."
        )),
        .init("A paraphrase leaves a whole requirement intact", seed: [
            .add(.fact, "Store spare batteries in the locked cabinet in reception."),
        ], .init(
            "Just to repeat what we already agreed, the spare batteries go in the locked reception cupboard."
        )),
        .init("A repeated requirement next to a genuinely new one", seed: [
            .add(.fact, "The lab stays open until 8 pm on Fridays."),
        ], .init(
            "The lab still closes at eight on Friday nights. On Saturdays it closes at noon because the building is unstaffed after lunch.",
            .add(.fact, "lab", "saturday|saturdays", "noon|midday|12 pm", "unstaffed|no staff|not staffed", "after lunch")
        )),
        .init("Filler by itself adds no items", seed: [
            .add(.fact, "The studio is booked for Tuesday."),
        ], .init("Um, right, let me think for a second. That's all for now.")),
        .init("An unfinished assignment supplies only the task", format: .tasks, .init(
            "One action item: check the invoice totals against the purchase orders. We haven't picked anyone or agreed a deadline yet.",
            .add(.task, "invoice totals", "purchase orders", excludes: ["tbd|to be determined", "unassigned", "no deadline"])
        )),
        .init("One removal does not touch the similarly named item", seed: [
            .add(.fact, "Use the printer checkout form for long loans."),
            .add(.fact, "Use the tablet checkout form for all loans."),
        ], .init(
            "Remove the printer checkout form requirement. The tablet checkout form is still required.",
            .remove("printer checkout form")
        )),
        .init("All items can be removed and a later phrase starts fresh", seed: [
            .add(.fact, "Use the orange signs in the foyer."),
        ], .init(
            "Remove the orange signs from the plan.",
            .remove("orange signs")
        ), .init(
            "Use blue arrows at the main entrance to direct visitors to the upstairs waiting area.",
            .add(.fact, "blue arrows", "main entrance", "upstairs", "waiting area")
        )),
        .init("Two deadlines change independently", seed: [
            .add(.task, "Omar should send the design brief by Monday to give the studio a day to review."),
            .add(.task, "Lin should confirm the print quote by Wednesday before placing the order."),
            .add(.fact, "Use recycled paper for the final brochure."),
        ], format: .outline, .init(
            "Push Omar's design brief to Thursday and bring Lin's print quote forward to Tuesday. All the other details still apply.",
            .update("omar", requires: ["omar", "design brief", "thursday", "studio", "day", "review"], excludes: ["monday"]),
            .update("lin", requires: ["lin", "print quote", "tuesday", "before", "order"], excludes: ["wednesday"])
        )),
        .init("An address correction preserves access and privacy instructions", seed: [
            .add(.task, "Tess should deliver the sealed envelopes to 14 Banksia Street via the side entrance by 4 pm Friday."),
        ], .init(
            "That's 40 Banksia Street for the envelopes, not 14. Use the same entrance and keep the envelopes sealed.",
            .update("sealed envelopes", requires: ["tess", "sealed envelopes", "40 banksia street|forty banksia street",
                "side entrance", "4 pm|four pm", "friday"], excludes: ["14|fourteen"])
        )),
    ]
}

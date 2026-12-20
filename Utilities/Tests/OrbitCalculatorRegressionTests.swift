// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added by YQ Software Solutions on 2026-12-20 for the command bar calculator.

import Foundation

enum OrbitCalculatorRegressionTests {
    static func run(_ suite: TestSuite) {
        let english = Locale(identifier: "en_US")
        func answer(_ text: String) -> CommandBarCalculator.Result? {
            CommandBarCalculator.evaluate(text, locale: english, decimalSeparator: ".", groupingSeparator: ",")
        }

        let samples: [(String, Double)] = [
            ("-2^2^3", -256), ("2^-2^2", 0.0625), ("2^3 squared", 512),
            ("4(3+2)^2", 100), ("sqrt(4 cm2) to mm", 20),
            ("5ft3/4 in to mm", 1543.05), ("5ft3 to in3", 8640),
            ("3/25 ms to Hz to kHz", 0.12), ("3/25 ms to s", 0.00012),
            ("180km/2h to min/km to km/h", 90), ("2 mA * 3 V to mW", 6),
            ("4 MW to mW", 4_000_000_000), ("10kg + 5% + 1lb to g", 10953.59237),
        ]
        for (input, value) in samples {
            suite.expect(answer(input)?.value == value, "Expected \(input) to evaluate to \(value)")
        }
        let unfinished = answer("min([2+4];max(4;3")
        suite.expect(unfinished?.value == 4 && unfinished?.closingBrackets == "))",
                     "Nested calls close only their open frames")
        for input in ["min([2+4);3]", "max(2;)", "1 MV to V", "1 kg + (10%)",
                      "2026-01-31=", "2 squared cubed", "0 km/h to min/km"] {
            suite.expect(answer(input) == nil, "Leave \(input) to search")
        }
        let localized = CommandBarCalculator.evaluate("max(12,5; 1.234,5)", locale: Locale(identifier: "de_DE"),
                                                       decimalSeparator: ",", groupingSeparator: ".")
        suite.expect(localized?.value == 1234.5 && localized?.reusableExpression == "1234,5",
                     "Tab keeps a decimal comma and drops grouping inside a function")
        let rate = answer("2m/1s/2s")?.reusableExpression
        suite.expect(rate.flatMap { answer($0 + " * 3s * 2s to m") }?.value == 6,
                     "A reused acceleration keeps both time factors")
        let split = answer("-61 s to timespan")
        suite.expect(split != nil && split?.value == nil && split?.reusableExpression == nil,
                     "A negative split has no single reusable reading")

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let instant = Date(timeIntervalSince1970: 1_785_240_000)
        func date(_ text: String) -> CommandBarDates.Result? {
            CommandBarDates.evaluate(text, now: instant, calendar: calendar, locale: english)
        }
        suite.expect(date("in 1 day 2 weeks") == date("in 1 day") && date("in 1 day") != nil,
                     "The first valid quantity determines the shift")
        suite.expect(date("in 10001 days") == nil && date("in 10000 days") != nil,
                     "The calendar shift limit is inclusive")
        suite.expect(date("days until 4/31") == nil, "April dates cannot roll into May")
        suite.expect(date("time in nova york") == date("time in New York") && date("time in New York") != nil,
                     "Multiword aliases select the same clock and local day")
    }
}

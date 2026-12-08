import XCTest
@testable import IntonationCore

final class MEIReaderTests: XCTestCase {
    private func mei(scoreDef: String = "", measures: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <mei xmlns="http://www.music-encoding.org/ns/mei" meiversion="5.1">
          <music><body><mdiv><score>
            <scoreDef>\(scoreDef)</scoreDef>
            <section>\(measures)</section>
          </score></mdiv></body></music>
        </mei>
        """
    }

    func testKeySignature() {
        XCTAssertEqual(MEIReader.keySignature(mei(scoreDef: #"<keySig sig="2s"/>"#, measures: "")).fifths, 2)
        XCTAssertEqual(MEIReader.keySignature(mei(scoreDef: #"<staffDef key.sig="1f"/>"#, measures: "")).fifths, -1)
        XCTAssertEqual(MEIReader.keySignature(mei(measures: "")).fifths, 0)
    }

    /// Verovio's MEI for C major ABC loaded after an F major piece: the B carries a stale
    /// accid.ges="f". The written pitch must still be B natural.
    func testIgnoresStaleGesturalAccidentals() {
        let doc = mei(measures: """
        <measure xml:id="m1"><staff n="1"><layer n="1">
          <note xml:id="n1" dur="4" oct="4" pname="g"/>
          <note xml:id="n2" dur="4" oct="4" pname="a"/>
          <note xml:id="n3" dur="4" oct="4" pname="b" accid.ges="f"/>
          <note xml:id="n4" dur="4" oct="5" pname="c"><accid xml:id="a1" accid="s"/></note>
        </layer></staff></measure>
        <measure xml:id="m2"><staff n="1"><layer n="1">
          <note xml:id="n5" dur="4" oct="5" pname="c"><accid xml:id="a2" accid="n"/></note>
          <note xml:id="n6" dur="4" oct="4" pname="b"><accid xml:id="a3" accid="f"/></note>
          <note xml:id="n7" dur="2" oct="4" pname="b" accid.ges="f"/>
        </layer></staff></measure>
        """)
        let p = MEIReader.pitches(doc, key: KeySignature(fifths: 0))
        XCTAssertEqual(p["n1"]?.description, "G4")
        XCTAssertEqual(p["n2"]?.description, "A4")
        XCTAssertEqual(p["n3"]?.description, "B4")
        XCTAssertEqual(p["n4"]?.description, "C#5")
        XCTAssertEqual(p["n5"]?.description, "C5")
        XCTAssertEqual(p["n6"]?.description, "Bb4")
        XCTAssertEqual(p["n7"]?.description, "Bb4", "accidental carries through the bar")
    }

    func testKeySignatureAndBarlineReset() {
        let doc = mei(scoreDef: #"<keySig sig="2s"/>"#, measures: """
        <measure><staff n="1"><layer n="1">
          <note xml:id="n1" oct="4" pname="f"/>
          <note xml:id="n2" oct="5" pname="c"><accid accid="n"/></note>
          <note xml:id="n3" oct="5" pname="c"/>
          <note xml:id="n4" oct="4" pname="c"/>
        </layer></staff></measure>
        <measure><staff n="1"><layer n="1">
          <note xml:id="n5" oct="5" pname="c"/>
        </layer></staff></measure>
        """)
        let p = MEIReader.pitches(doc, key: MEIReader.keySignature(doc))
        XCTAssertEqual(p["n1"]?.description, "F#4")
        XCTAssertEqual(p["n2"]?.description, "C5")
        XCTAssertEqual(p["n3"]?.description, "C5", "natural carries in the bar")
        XCTAssertEqual(p["n4"]?.description, "C#4", "other octave keeps the key's sharp")
        XCTAssertEqual(p["n5"]?.description, "C#5", "barline resets")
        XCTAssertEqual(p["n1"]?.midi, 66)
    }
}

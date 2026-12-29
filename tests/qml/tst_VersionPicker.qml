import QtQuick
import QtTest

import "../../qml"

// A package's version dropdown, in its details.
TestCase {
    id: testCase
    name: "VersionPicker"
    width: 400
    height: 300
    visible: true
    when: windowShown

    Component { id: pickerComp; VersionPicker { width: 160 } }
    Component { id: spyComp; SignalSpy { signalName: "versionPicked" } }

    function make(versions, index) {
        const picker = createTemporaryObject(pickerComp, testCase, { versions: versions, selectedIndex: index })
        verify(picker)
        return picker
    }

    function test_the_versions_the_catalogue_has() {
        const picker = make(["0.4.0", "0.3.1"], 1)
        compare(picker.count, 2)
        compare(picker.currentIndex, 1)
        compare(picker.displayText, "0.3.1")
        compare(make([], 0).displayText, "")
    }

    function test_picking_another_version_asks_for_it() {
        const picker = make(["0.4.0", "0.3.1"], 0)
        const spy = createTemporaryObject(spyComp, testCase, { target: picker })
        picker.activated(0)
        compare(spy.count, 0, "the one it is on")
        picker.activated(1)
        compare(spy.count, 1)
        compare(spy.signalArguments[0][0], 1)
    }
}

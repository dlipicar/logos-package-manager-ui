pragma Singleton
import QtQuick

// No backend: each test hands the page a FakeBackend of its own.
QtObject {
    property var packages: null
}

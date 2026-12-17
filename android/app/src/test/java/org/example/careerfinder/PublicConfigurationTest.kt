package org.example.careerfinder

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class PublicConfigurationTest {
    @Test fun reservedHostStaysOffline() {
        assertTrue(ServicePages.isPlaceholder("https://CAREER-FINDER.example:443/api/discovery/sources"))
        assertTrue(ServicePages.isPlaceholder("https://career-finder.example./privacy"))
        assertFalse(ServicePages.isPlaceholder("https://jobs.example.org"))
    }
}

package io.f7z.spiti

import android.content.Intent
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.test.ext.junit.runners.AndroidJUnit4
import io.f7z.spiti.state.WorkspaceUiState
import io.f7z.spiti.ui.theme.SpitiTheme
import io.f7z.spiti.ui.views.ContactAction
import io.f7z.spiti.ui.views.ContactDetailScreen
import io.f7z.spiti.ui.views.intent
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class ContactDetailUiTest {
    @get:Rule
    val composeRule = createComposeRule()

    @Test
    fun rendersContactDetailsAndRequestsEditorExplicitly() {
        var editorRequests = 0
        showContact(contactMarkdown, onEdit = { editorRequests++ })

        composeRule.onNodeWithTag("contact-detail-view").assertIsDisplayed()
        composeRule.onNodeWithText("Rhea Example").assertIsDisplayed()
        composeRule.onNodeWithText("Coordinator · Example Studio").assertIsDisplayed()
        composeRule.onNodeWithTag("contact-action-call").assertIsDisplayed()
        composeRule.onNodeWithTag("contact-action-website").performScrollTo().assertIsDisplayed()
        composeRule.onNodeWithText("Ada's reception desk").performScrollTo().assertIsDisplayed()
        composeRule.onNodeWithText("Ask about the studio #contacts").performScrollTo().assertIsDisplayed()
        composeRule.onNodeWithTag("contact-detail-edit").performScrollTo().performClick()
        composeRule.runOnIdle { assertEquals(1, editorRequests) }
        composeRule.onNodeWithTag("contact-action-message").performScrollTo().performClick()
        composeRule.onNodeWithText("WhatsApp").assertIsDisplayed()
        composeRule.onNodeWithText("Messages").assertIsDisplayed()
    }

    @Test
    fun lockedContactOffersReadActionsWithoutEditing() {
        showContact(contactMarkdown.replace("type: contact", "type: contact\nlock: true"))
        composeRule.onNodeWithTag("contact-detail-edit").assertDoesNotExist()
        composeRule.onNodeWithTag("contact-action-email").assertIsDisplayed()
        composeRule.onNodeWithText("Rhea Example").assertIsDisplayed()
    }

    @Test
    fun contactActionsUseDraftIntentsAndRejectUnexpectedTargets() {
        val phone = "+1 (202) 555-0101"
        val call = requireNotNull(ContactAction.Call.intent(phone))
        assertEquals(Intent.ACTION_DIAL, call.action)
        assertEquals("+12025550101", call.data?.schemeSpecificPart)
        val sms = requireNotNull(ContactAction.Message.intent(phone))
        assertEquals(Intent.ACTION_SENDTO, sms.action)
        assertEquals("smsto", sms.data?.scheme)
        assertEquals("+12025550101", sms.data?.schemeSpecificPart)
        val viber = requireNotNull(ContactAction.Viber.intent(phone))
        assertEquals("com.viber.voip", viber.`package`)
        assertEquals("+12025550101", viber.data?.getQueryParameter("number"))
        val email = requireNotNull(ContactAction.Email.intent("rhea@example.test"))
        assertEquals(Intent.ACTION_SENDTO, email.action)
        assertEquals("rhea@example.test", email.data?.schemeSpecificPart)
        assertNull(ContactAction.Email.intent("rhea@example.test?bcc=other@example.test"))
        assertNull(ContactAction.Website.intent("file:///private/notes.md"))
        assertNull(ContactAction.Website.intent("https:///private/notes.md"))
        assertEquals("https://example.test", ContactAction.Website.intent("example.test")?.dataString)
        assertEquals("geo:0,0?q=Caf%C3%A9%20%26%20Studio", ContactAction.Maps.intent("Café & Studio")?.dataString)
    }

    private fun showContact(markdown: String, onEdit: () -> Unit = {}) {
        val path = "contacts/rhea.md"
        val state = WorkspaceUiState(activeGroupId = "synthetic", notesMap = mapOf(path to markdown))
        composeRule.setContent {
            SpitiTheme {
                ContactDetailScreen(
                    notePath = path,
                    state = state,
                    readAssetBytes = { null },
                    onOpenNote = {},
                    onOpenTag = {},
                    onEdit = onEdit,
                )
            }
        }
    }

    private val contactMarkdown = """
        ---
        type: contact
        role: Coordinator
        company: Example Studio
        mobile: "+1 (202) 555-0101"
        email: rhea@example.test
        address: 1 Example Street
        website: example.test
        reception: Ada's reception desk
        ---
        # Rhea Example

        Ask about the studio #contacts
    """.trimIndent()
}

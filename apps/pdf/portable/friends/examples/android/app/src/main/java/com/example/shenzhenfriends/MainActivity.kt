package com.example.shenzhenfriends

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import app.shenzhen.friends.plugin.FriendsHost
import app.shenzhen.friends.plugin.FriendsPanel
import app.shenzhen.friends.plugin.FriendsSettings
import app.shenzhen.friends.plugin.FriendsTheme

/** The example's own look: a warm orange Material 3 scheme, so the panel can be seen taking it. */
private val Light = lightColorScheme(
    primary = Color(0xFFB4441C), onPrimary = Color.White,
    primaryContainer = Color(0xFFFFDBCF), onPrimaryContainer = Color(0xFF3A0B00),
    secondaryContainer = Color(0xFFF8DED6), surface = Color(0xFFFFF8F6), background = Color(0xFFFFF8F6),
)
private val Dark = darkColorScheme(primary = Color(0xFFFFB59C), onPrimary = Color(0xFF5E1700))

@Composable
private fun ExampleTheme(content: @Composable () -> Unit) =
    MaterialTheme(colorScheme = if (isSystemInDarkTheme()) Dark else Light, content = content)

class MainActivity : ComponentActivity() {
    @OptIn(ExperimentalMaterial3Api::class)
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        setContent {
            ExampleTheme {
                // After the first frame: Friends starts (or asks the phone's Friends app for access).
                LaunchedEffect(Unit) { FriendsHost.start() }
                var tab by remember { mutableIntStateOf(0) }
                Scaffold(
                    topBar = { TopAppBar(title = { Text("Shenzhen Friends example") }) },
                    bottomBar = {
                        NavigationBar {
                            NavigationBarItem(selected = tab == 0, onClick = { tab = 0 }, icon = {}, label = { Text("Friends") })
                            NavigationBarItem(selected = tab == 1, onClick = { tab = 1 }, icon = {}, label = { Text("Settings") })
                        }
                    },
                ) { padding ->
                    Box(Modifier.padding(padding).imePadding().fillMaxSize()) {
                        if (tab == 0) {
                            // A tab under the app's own top bar: no back arrow of the panel's own.
                            FriendsPanel(modifier = Modifier.fillMaxSize(), theme = FriendsTheme.fromMaterial(backArrow = false))
                        } else {
                            FriendsSettings(modifier = Modifier.fillMaxSize(), theme = FriendsTheme.fromMaterial())
                        }
                    }
                }
            }
        }
    }
}

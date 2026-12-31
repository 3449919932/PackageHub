package com.packagehub.app

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.viewModels
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.runtime.SideEffect
import androidx.core.view.WindowCompat
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.consumeWindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.sp
import com.packagehub.app.ui.AppLockScreen
import com.packagehub.app.ui.ExploreScreen
import com.packagehub.app.ui.LoginScreen
import com.packagehub.app.ui.NetdiskScreen
import com.packagehub.app.ui.PackageHubTheme
import com.packagehub.app.ui.ProjectDetailScreen
import com.packagehub.app.ui.ProjectsScreen
import com.packagehub.app.ui.PublicRepoDetailScreen
import com.packagehub.app.ui.SettingsScreen
import com.packagehub.app.ui.SourceDetailScreen
import com.packagehub.app.ui.SourcesScreen
import com.packagehub.app.ui.StarredScreen

class MainActivity : ComponentActivity() {
    private val vm: AppViewModel by viewModels()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        setContent {
            PackageHubTheme {
                val dark = isSystemInDarkTheme()
                SideEffect {
                    val controller = WindowCompat.getInsetsController(
                        this@MainActivity.window,
                        this@MainActivity.window.decorView
                    )
                    controller.isAppearanceLightStatusBars = !dark
                    controller.isAppearanceLightNavigationBars = !dark
                }
                AppRoot(vm)
            }
        }
    }
}

private data class TabItem(val label: String, val emoji: String)

private val tabs = listOf(
    TabItem("项目", "📦"),
    TabItem("软件源", "📚"),
    TabItem("网盘", "☁️"),
    TabItem("发现", "🌐"),
    TabItem("设置", "⚙️")
)

@Composable
fun AppRoot(vm: AppViewModel) {
    val appLockEnabled by vm.appLockEnabled.collectAsState()
    var appUnlocked by rememberSaveable { mutableStateOf(false) }
    if (appLockEnabled && !appUnlocked) {
        AppLockScreen(vm = vm, onUnlocked = { appUnlocked = true })
        return
    }
    var tab by rememberSaveable { mutableIntStateOf(0) }
    var showLogin by rememberSaveable { mutableStateOf(false) }
    var selectedRepo by remember { mutableStateOf<Repo?>(null) }
    var selectedSource by remember { mutableStateOf<RepoSource?>(null) }
    var publicTarget by remember { mutableStateOf<PublicTarget?>(null) }
    var showStarred by rememberSaveable { mutableStateOf(false) }
    val token by vm.token.collectAsState()

    LaunchedEffect(token) {
        if (token != null) {
            if (showLogin) showLogin = false
            vm.loadRepos()
        } else {
            selectedRepo = null
            publicTarget = null
            showStarred = false
        }
    }

    val repo = selectedRepo
    val source = selectedSource
    val target = publicTarget

    when {
        showLogin -> {
            LoginScreen(
                vm = vm,
                onBack = { showLogin = false }
            )
        }
        repo != null -> {
            ProjectDetailScreen(
                vm = vm,
                repo = repo,
                onBack = { selectedRepo = null }
            )
        }
        source != null -> {
            SourceDetailScreen(
                vm = vm,
                source = source,
                onBack = { selectedSource = null }
            )
        }
        target != null -> {
            PublicRepoDetailScreen(
                vm = vm,
                target = target,
                onBack = { publicTarget = null }
            )
        }
        showStarred -> {
            StarredScreen(
                vm = vm,
                onBack = { showStarred = false },
                onOpenPublic = { publicTarget = it }
            )
        }
        else -> {
            Scaffold(
                containerColor = MaterialTheme.colorScheme.background,
                contentWindowInsets = WindowInsets(0, 0, 0, 0),
                bottomBar = {
                    NavigationBar(containerColor = MaterialTheme.colorScheme.surface) {
                        tabs.forEachIndexed { index, item ->
                            NavigationBarItem(
                                selected = tab == index,
                                onClick = { tab = index },
                                icon = {
                                    Text(
                                        text = item.emoji,
                                        fontSize = 17.sp
                                    )
                                },
                                label = {
                                    Text(
                                        text = item.label,
                                        fontSize = 11.sp,
                                        fontWeight = if (tab == index) FontWeight.SemiBold else FontWeight.Normal
                                    )
                                }
                            )
                        }
                    }
                }
            ) { padding ->
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .padding(padding)
                        .consumeWindowInsets(padding)
                ) {
                    when (tab) {
                        0 -> ProjectsScreen(
                            vm = vm,
                            onOpenRepo = { selectedRepo = it },
                            onLogin = { showLogin = true }
                        )
                        1 -> SourcesScreen(
                            vm = vm,
                            onOpenSource = { selectedSource = it }
                        )
                        2 -> NetdiskScreen(
                            vm = vm,
                            onLogin = { showLogin = true }
                        )
                        3 -> ExploreScreen(
                            vm = vm,
                            onOpenPublic = { publicTarget = it },
                            onOpenStarred = { showStarred = true }
                        )
                        else -> SettingsScreen(
                            vm = vm,
                            onLogin = { showLogin = true }
                        )
                    }
                }
            }
        }
    }
}
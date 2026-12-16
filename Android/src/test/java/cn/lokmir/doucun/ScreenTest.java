package cn.lokmir.doucun;

import android.view.*;
import android.widget.*;
import org.json.JSONArray;
import org.json.JSONObject;
import org.junit.*;
import org.junit.runner.RunWith;
import org.robolectric.*;
import org.robolectric.annotation.Config;
import static org.junit.Assert.*;

@RunWith(RobolectricTestRunner.class)
@Config(sdk=34,qualifiers="w360dp-h800dp-night")
public class ScreenTest {
    @Test public void repeatedReturnsAndShareIntentsQueueWithoutChangingActivePage(){
        try(var controller=Robolectric.buildActivity(Main.class).setup()){
            Main a=controller.get();
            String first="https://v.douyin.com/First/",second="https://v.douyin.com/Second/";
            String third="https://v.douyin.com/Third/";
            a.input.setText(first);a.original=first;a.loading=true;
            a.inspectCopy(first,1);
            a.inspectCopy(second,2);
            a.inspectCopy(second+"?share=extra",3);
            a.inspectCopy(null,4);
            a.incoming(new android.content.Intent(android.content.Intent.ACTION_SEND)
                .putExtra(android.content.Intent.EXTRA_TEXT,"分享 "+third));
            assertEquals(first,a.input.getText().toString());
            assertEquals(java.util.Arrays.asList(second,third),a.downloads.pending());
            assertTrue(a.queueButton.getText().toString().contains("等待 2 条"));
            a.loading=false;
            assertEquals(second,a.downloads.claim());
            DownloadQueue restarted=new DownloadQueue(new Store(a));
            assertEquals(second,restarted.claim());
            restarted.finish(second,true);
            assertEquals(third,restarted.claim());
            restarted.finish(third,false);
            restarted.retryAll();assertEquals(second,restarted.claim());
            restarted.finish(second,false);
            assertNull(restarted.claim());
        }
    }
    @Test public void queueSkipsActiveAndRepeatedWorksAndAllowsRemoval()throws Exception{
        try(var controller=Robolectric.buildActivity(Main.class).setup()){
            Main a=controller.get();
            String url="https://www.douyin.com/video/1234567890123456789";
            String other="https://www.douyin.com/note/2234567890123456789";
            a.db.checkpoint(new JSONArray().put("test"),"1234567890123456789",url,"paused","https://v.douyin.com/First/");
            assertFalse(a.downloads.offer("https://v.douyin.com/First/",""));
            assertFalse(a.downloads.offer(url+"?test=1",""));
            assertFalse(a.downloads.offer("https://invalid.example/video/123",""));
            assertTrue(a.downloads.offer(other,""));
            assertFalse(a.downloads.offer(other+"?share=2",""));
            assertEquals("paused",a.db.p.getString("state",""));
            a.downloads.remove(other);assertEquals(0,a.downloads.count());
            assertTrue(a.pending());a.db.clearTask();
        }
    }
    @Test public void cacheControlsInHistory(){
        try(var controller=Robolectric.buildActivity(Main.class).setup()){
            Main a=controller.get();a.show("最近保存");layout(a);
            assertNotNull(find(a.body,"缓存保留时间"));
            assertNotNull(find(a.body,"15 天"));
            assertNotNull(find(a.body,"缓存上限"));
            assertNotNull(find(a.body,"1 GB"));
            assertNotNull(find(a.body,"缓存占用"));
            assertNotNull(find(a.body,"清除所有缓存"));
        }
    }
    @Test public void failuresKeepTheirOwnLinksThroughRetryAndExport(){
        try(var controller=Robolectric.buildActivity(Main.class).setup()){
            Main a=controller.get();
            String id="1234567890123456789",shortLink="https://v.douyin.com/Mock-X_3/";
            String page="https://www.iesdouyin.com/share/video/"+id+"/?signature=SECRET";
            a.db.p.edit().remove("errors").putBoolean("logs",true).apply();
            a.db.add("errors","旧版记录",100);
            a.db.checkpoint(new JSONArray().put("task"),id,page,"running",shortLink+"?token=PRIVATE");
            a.db.fail("下载跳转未通过安全检查");
            a.db.checkpoint(new JSONArray().put("task"),id,page,"failed");
            a.autoRenew=true;a.original=shortLink;a.source=page;a.failure("刷新失败");
            a.db.clearTask();
            a.original="https://v.douyin.com/Second/";a.source=a.original;a.failure("网页加载超时");
            String report=Report.text(a.db);
            assertTrue(report.contains("旧版记录"));
            assertTrue(report.contains(shortLink));
            assertTrue(report.contains("https://www.douyin.com/video/"+id));
            assertFalse(report.contains("SECRET")||report.contains("PRIVATE"));
            assertTrue(a.db.array("errors").optString(0).contains("/Second/"));
            assertFalse(a.db.array("errors").optString(0).contains(id));
            assertFalse(a.db.p.contains("original"));
            a.show("故障记录");
            assertNotNull(find(a.body,"旧版记录"));
            a.db.p.edit().putBoolean("logs",false).apply();
            a.db.fail("禁止记录",page,shortLink);
            assertEquals(report,Report.text(a.db));
        }
    }
    View find(View v,String text){
        if(v instanceof TextView t && t.getText().toString().startsWith(text))return t;
        if(v instanceof ViewGroup group)for(int i=0;i<group.getChildCount();i++){
            View match=find(group.getChildAt(i),text);
            if(match!=null)return match;
        }
        return null;
    }
    void layout(Main a){
        int w=(int)(360*a.getResources().getDisplayMetrics().density);
        a.root.measure(View.MeasureSpec.makeMeasureSpec(w,View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(a.dp(800),View.MeasureSpec.EXACTLY));
        a.root.layout(0,0,w,a.dp(800));
    }
    @Test public void failedVideoRefreshExplainsDownloadStage()throws Exception{
        try(var controller=Robolectric.buildActivity(Main.class).setup()){
            Main a=controller.get();
            String id="1234567890123456789",page="https://www.douyin.com/video/"+id;
            JSONObject response=new JSONObject()
                .put("page",page).put("candidates",new JSONArray().put(new JSONObject()
                    .put("kind","video").put("url","https://v3.douyinvod.com/clip.mp4")));
            JSONArray tasks=Parser.plan(response,true);
            assertEquals(1,tasks.length());
            a.db.checkpoint(tasks,id,page,"failed");
            a.autoRenew=true;a.refreshing=true;a.loading=true;
            a.route="作品页";a.httpStatus=200;
            a.accept(response,tasks);
            assertTrue(a.progress.getText().toString().contains("视频下载失败"));
            assertTrue(a.progress.getText().toString().contains("新播放地址"));
            assertFalse(a.progress.getText().toString().contains("WebView"));
            assertTrue(a.db.array("errors").optString(0).contains("自动刷新"));
            assertFalse(a.autoRenew||a.refreshing||a.loading);
            assertTrue(a.pending());
            a.db.clearTask();
            a.failure("作品编号发生变化");
            assertTrue(a.progress.getText().toString().startsWith("作品编号发生变化"));
        }
    }
    @Test public void albumActionIsBesideShareAndNeedsSelection()throws Exception{
        try(var controller=Robolectric.buildActivity(Main.class).setup()){
            Main a=controller.get();
            a.db.p.edit().putBoolean("history",false).apply();
            a.show("主页");layout(a);
            assertNotNull(find(a.body,"分享 ›"));
            a.show("分享");layout(a);
            assertEquals("保存到本地相册",a.saveLocal.getText().toString());
            assertSame(a.send.getParent(),a.saveLocal.getParent());
            assertFalse(a.saveLocal.isEnabled());assertFalse(a.send.isEnabled());
            a.selected.put(android.net.Uri.parse("doucun://recent/item"),new JSONObject().put("cache","sample"));
            a.mark();
            assertTrue(a.saveLocal.isEnabled());assertTrue(a.send.isEnabled());
        }
    }
    @Test public void settingsAndHome(){
        try(var controller=Robolectric.buildActivity(Main.class).setup()){
            Main a=controller.get();
            layout(a);
            for(String t:new String[]{"下载到 App","分享 ›"}){
                View card=(View)find(a.body,t).getParent();
                assertTrue(card.getHeight()>=a.dp(140)&&card.getWidth()>0);
            }
            String[] check={"回到 App 时自动下载","同时保存动态片段","显示模式","显示最近保存","自动记录失败","设置软件权限"};
            for(int n=0;n<check.length;n++){
                a.show("设置");layout(a);
                View tile=(View)find(a.body,a.topics[n]+" ›").getParent();
                assertTrue(tile.getHeight()>=a.dp(140)&&tile.getWidth()>0);
                assertTrue(tile.performClick());layout(a);
                assertEquals(a.topics[n],a.page);
                assertTrue(find(a.body,check[n]).getHeight()>0);
            }
            a.show("保存设置");
            find(a.body,"回到 App 时自动下载").performClick();
            assertFalse(new Store(a).on("auto"));
        }
    }
}

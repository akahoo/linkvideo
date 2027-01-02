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
    public static class RetryScreen extends Main {
        int reloads;
        @Override void browse(String link,String probe){reloads++;}
    }
    @Test public void terminalPageDoesNotScheduleRetry(){
        RetryScreen a=Robolectric.buildActivity(RetryScreen.class).setup().get();
        String link="https://www.douyin.com/video/7345678901234567890";
        a.expected=Parser.work(link);a.source=link;a.original=link;a.loading=true;a.resumed=true;a.pageAttempts=1;
        a.finishPage(link,"","页面当前显示：作品已删除");
        Shadows.shadowOf(android.os.Looper.getMainLooper()).idleFor(1600,java.util.concurrent.TimeUnit.MILLISECONDS);
        assertEquals(0,a.reloads);assertFalse(a.loading);
        assertTrue(Transfer.storageFull(new java.io.IOException(new java.io.IOException("ENOSPC"))));
        assertFalse(Transfer.storageFull(new java.io.IOException("HTTP 403")));
    }
    @Test public void guideAndRetryPolicy(){
        RetryScreen a=Robolectric.buildActivity(RetryScreen.class).setup().get();
        a.show("设置");
        assertEquals("使用说明",a.topics[5]);
        a.show(a.topics[5]);
        assertTrue(a.guide.getUrl().startsWith("file:///android_asset/Guide.html"));
        assertTrue(a.guide.getSettings().getBlockNetworkLoads());
        a.onBackPressed();assertNull(a.guide);
        a.show("主页");
        verifyRetryTiming(a,"https://www.douyin.com/video/7345678901234567890");
        verifyRetryTiming(a,"https://www.xiaohongshu.com/explore/6789abcdef0123456789abcd?xsec_token=secret");
    }
    private void verifyRetryTiming(RetryScreen a,String link){
        int before=a.db.array("errors").length();
        a.expected=Parser.work(link);a.source=link;a.original=link;a.loading=true;a.resumed=true;a.pageAttempts=1;a.reloads=0;
        var clock=Shadows.shadowOf(android.os.Looper.getMainLooper());
        for(int i=0;i<5;i++){
            a.finishPage(link,"","超时");
            clock.idleFor(1499,java.util.concurrent.TimeUnit.MILLISECONDS);assertEquals(i,a.reloads);
            clock.idleFor(1,java.util.concurrent.TimeUnit.MILLISECONDS);assertEquals(i+1,a.reloads);
        }
        assertEquals(before,a.db.array("errors").length());
        a.finishPage(link,"","超时");
        assertEquals(before+1,a.db.array("errors").length());
        assertFalse(a.db.array("errors").toString().contains("secret"));
        a.loading=true;a.pageAttempts=1;
        a.finishPage(link,"","超时");a.closeWeb();
        clock.idleFor(1500,java.util.concurrent.TimeUnit.MILLISECONDS);assertEquals(5,a.reloads);
    }
    public static class PreviewShareScreen extends Main {
        java.util.List<android.net.Uri> sent;
        java.util.Map<android.net.Uri,JSONObject> snapshot;
        int previews;
        @Override void preview(android.net.Uri uri,JSONObject item){previews++;}
        boolean wechat;
        @Override void dispatch(java.util.ArrayList<android.net.Uri> list,boolean wx,java.util.Map<android.net.Uri,JSONObject> source){
            sent=list;snapshot=source;wechat=wx;
        }
    }
    @Test public void albumCoverAndPreviewKeepFirstSlotAfterOutOfOrderDownloads()throws Exception{
        try(var controller=Robolectric.buildActivity(PreviewShareScreen.class).setup()){
            PreviewShareScreen a=controller.get();
            android.net.Uri first=android.net.Uri.parse("content://media/images/1");
            a.db.record("album","4p",first,false,0,null);
            a.db.record("album","3v",android.net.Uri.parse("content://media/video/3"),true,0,null);
            a.db.record("album","1p",first,false,0,null);
            a.db.record("album","2p",android.net.Uri.parse("content://media/images/2"),false,0,null,false,"live-original");
            a.show("主页");
            ViewGroup panel=(ViewGroup)find(a.body,"作品库").getParent().getParent();
            GridLayout grid=(GridLayout)panel.getChildAt(1);
            Main.Thumb thumb=(Main.Thumb)((ViewGroup)grid.getChildAt(0)).getChildAt(0);
            assertEquals("1p",thumb.item.getString("id"));
            Main.PreviewDialog preview=a.new PreviewDialog(thumb.source,thumb.item);
            assertEquals(0,preview.index);
            assertEquals("2p",preview.items.get(1).getString("id"));
            assertEquals("3v",preview.items.get(2).getString("id"));
            assertEquals(3,a.new PreviewDialog(first,preview.items.get(3)).index);
        }
    }
    private void tapLibrary(View panel,float x,float y){
        long now=android.os.SystemClock.uptimeMillis();
        for(int action:new int[]{MotionEvent.ACTION_DOWN,MotionEvent.ACTION_UP}){
            MotionEvent event=MotionEvent.obtain(now,now+action*40,action,x,y,0);
            try{assertTrue(panel.dispatchTouchEvent(event));}finally{event.recycle();}
        }
        Shadows.shadowOf(android.os.Looper.getMainLooper()).idle();
    }
    @Test public void emptyLibraryHintOpensBrowsing() {
        try(var controller=Robolectric.buildActivity(PreviewShareScreen.class).setup()){
            PreviewShareScreen a=controller.get();layout(a);
            ViewGroup panel=(ViewGroup)find(a.body,"作品库").getParent().getParent();
            View hint=panel.getChildAt(1);
            tapLibrary(panel,panel.getWidth()/2f,hint.getTop()+hint.getHeight()/2f);
            assertEquals("分享",a.page);assertFalse(a.selecting);
            assertEquals("作品库",a.count.getText().toString());
            assertNotNull(find(a.body,"暂无符合条件的记录"));
        }
    }
    @Test public void libraryCardRoutesSpaceAndTilesSeparately()throws Exception{
        try(var controller=Robolectric.buildActivity(PreviewShareScreen.class).setup()){
            PreviewShareScreen a=controller.get();
            a.db.record("one","1p",android.net.Uri.parse("content://media/images/1"),false,0,null);
            a.db.record("two","1p",android.net.Uri.parse("content://media/images/2"),false,0,null);
            for(int zone=0;zone<4;zone++){
                a.show("主页");layout(a);
                ViewGroup panel=(ViewGroup)find(a.body,"作品库").getParent().getParent();
                GridLayout grid=(GridLayout)panel.getChildAt(1);
                View first=grid.getChildAt(0),second=grid.getChildAt(1);
                float y=grid.getTop()+first.getTop()+first.getHeight()/2f;
                tapLibrary(panel,grid.getLeft()+first.getLeft()+first.getWidth()/2f,y);
                assertEquals(zone+1,a.previews);assertEquals("主页",a.page);
                if(zone==0)tapLibrary(panel,grid.getLeft()+(first.getRight()+second.getLeft())/2f,y);
                if(zone==1)tapLibrary(panel,panel.getWidth()*.85f,y);
                if(zone==2)tapLibrary(panel,panel.getWidth()/2f,panel.getHeight()-a.dp(4));
                if(zone==3)tapLibrary(panel,panel.getWidth()-a.dp(4),y);
                assertEquals("分享",a.page);assertFalse(a.selecting);
                assertEquals("作品库",a.count.getText().toString());assertEquals(zone+1,a.previews);
            }
        }
    }
    @Test public void dateNarrowingCombinesWithVideoFilter()throws Exception{
        try(var controller=Robolectric.buildActivity(PreviewShareScreen.class).setup()){
            PreviewShareScreen a=controller.get();
            a.db.record("work","1v",android.net.Uri.parse("content://media/video/1"),true,1,null);
            a.db.record("work","2v",android.net.Uri.parse("content://media/video/2"),true,1,null);
            a.db.record("work","3p",android.net.Uri.parse("content://media/images/3"),false,0,null);
            JSONArray recent=a.db.array("recent");
            recent.getJSONObject(0).getJSONArray("items").getJSONObject(0).put("savedAt",123L);
            a.db.p.edit().putString("recent",recent.toString()).commit();
            a.openGallery(false);
            GridLayout grid=((Main.GalleryScroll)a.body.getParent()).grid;
            find(a.body,"视频").performClick();
            assertEquals(2,grid.getChildCount());
            find(a.body,"日期 ▾").performClick();
            android.app.AlertDialog dates=org.robolectric.shadows.ShadowAlertDialog.getLatestAlertDialog();
            Shadows.shadowOf(dates).clickOnItem(1);
            Shadows.shadowOf(android.os.Looper.getMainLooper()).idle();
            assertEquals(1,grid.getChildCount());
            find(a.body,"全部").performClick();
            assertEquals(2,grid.getChildCount());
        }
    }
    @Test public void galleryFiltersMixedWorkAndClearsHiddenSelections()throws Exception{
        try(var controller=Robolectric.buildActivity(PreviewShareScreen.class).setup()){
            PreviewShareScreen a=controller.get();
            a.db.record("work","1p",android.net.Uri.parse("content://media/images/1"),false,0,null);
            a.db.record("work","2p",android.net.Uri.parse("content://media/images/2"),false,0,null,false,"live-original");
            a.db.record("work","2m",android.net.Uri.parse("content://media/video/3"),true,10,null);
            a.openGallery(true);
            GridLayout grid=((Main.GalleryScroll)a.body.getParent()).grid;
            assertEquals(3,grid.getChildCount());
            grid.getChildAt(0).performClick();
            assertEquals(1,a.selected.size());
            find(a.body,"视频").performClick();
            assertTrue(a.selected.isEmpty());
            assertEquals(1,grid.getChildCount());
            Main.Thumb video=(Main.Thumb)((ViewGroup)grid.getChildAt(0)).getChildAt(0);
            assertEquals("2m",video.item.getString("id"));
            assertEquals(1,a.new PreviewDialog(video.source,video.item).items.size());
            assertNull(find(a.body,"仅本机"));
            for(String kind:new String[]{"图片","实况"}){
                find(a.body,kind).performClick();
                a.galleryScan.get(5,java.util.concurrent.TimeUnit.SECONDS);
                Shadows.shadowOf(android.os.Looper.getMainLooper()).idle();
                assertEquals(1,grid.getChildCount());
                if(grid.getChildCount()>0){
                    Main.Thumb tile=(Main.Thumb)((ViewGroup)grid.getChildAt(0)).getChildAt(0);
                    assertEquals(kind.equals("实况")?"2p":"1p",tile.item.getString("id"));
                }
            }
            find(a.body,"全部").performClick();
            assertEquals(3,grid.getChildCount());
            assertEquals(123L,Main.savedTime(new JSONObject().put("cachedAt",123)));
            assertTrue(Main.savedTime(video.item)>0);
        }
    }
    @Test public void exitStaysAvailableWhileSelecting()throws Exception{
        try(var controller=Robolectric.buildActivity(PreviewShareScreen.class).setup()){
            PreviewShareScreen a=controller.get();
            a.db.record("album","1p",android.net.Uri.parse("content://media/images/1"),false,0,null);
            a.openGallery(false);
            assertEquals("退出",a.galleryLeft.getContentDescription().toString());
            a.modeButton.performClick();
            ((Main.GalleryScroll)a.body.getParent()).grid.getChildAt(0).performClick();
            assertEquals("退出",a.galleryLeft.getContentDescription().toString());
            assertNull(a.galleryLeft.getBackground());
            assertNotNull(a.galleryLeft.getDrawable());
            assertEquals(ImageView.ScaleType.CENTER,a.galleryLeft.getScaleType());
            assertEquals(a.modeButton.getCurrentTextColor(),a.accent);
            a.galleryLeft.performClick();
            assertEquals("主页",a.page);
            a.openGallery(false);
            assertTrue(a.selected.isEmpty());
        }
    }
    @Test public void tapPreviewsUntilSelectionModeAndClearReturnsToBrowsing()throws Exception{
        try(var controller=Robolectric.buildActivity(PreviewShareScreen.class).setup()){
            PreviewShareScreen a=controller.get();
            a.db.record("first","1p",android.net.Uri.parse("content://media/images/1"),false,0,null);
            a.db.record("second","1v",android.net.Uri.parse("content://media/video/2"),true,0,null);
            a.openGallery(false);
            Main.GalleryScroll scroll=(Main.GalleryScroll)a.body.getParent();
            assertEquals("选择",a.modeButton.getText().toString());
            scroll.grid.getChildAt(0).performClick();
            scroll.grid.getChildAt(1).performClick();
            assertEquals(2,a.previews);
            assertTrue(a.selected.isEmpty());
            a.modeButton.performClick();
            assertEquals("取消",a.modeButton.getText().toString());
            scroll.grid.getChildAt(0).performClick();
            scroll.grid.getChildAt(1).performClick();
            assertEquals(2,a.selected.size());
            assertEquals(2,a.previews);
            a.modeButton.performClick();
            assertTrue(a.selected.isEmpty());
            assertEquals("选择",a.modeButton.getText().toString());
            scroll.grid.getChildAt(1).performClick();
            assertEquals(3,a.previews);
        }
    }
    @Test public void previewShareUsesOnlyVisibleMediaAndPreservesSelection()throws Exception{
        PreviewShareScreen screen=Robolectric.buildActivity(PreviewShareScreen.class).setup().get();
        android.net.Uri first=android.net.Uri.parse("doucun://recent/first.mp4");
        android.net.Uri second=android.net.Uri.parse("doucun://recent/second.jpg");
        JSONObject a=new JSONObject().put("uri",first.toString()).put("video",true);
        JSONObject b=new JSONObject().put("uri",second.toString()).put("video",false);
        JSONObject motion=new JSONObject().put("uri","doucun://recent/motion.jpg").put("video",false).put("edition","live-original");
        screen.selected.put(first,a);
        Main.PreviewDialog dialog=screen.new PreviewDialog(first,a);
        dialog.items.clear();dialog.items.add(a);dialog.items.add(b);dialog.items.add(motion);
        for(int i=0;i<3;i++)for(int choice=0;choice<2;choice++){
            dialog.index=i;
            dialog.shareCurrent();
            android.app.AlertDialog options=org.robolectric.shadows.ShadowAlertDialog.getLatestAlertDialog();
            assertEquals(2,options.getListView().getCount());
            assertEquals("分享源文件",options.getListView().getItemAtPosition(0));
            assertEquals("分享到微信",options.getListView().getItemAtPosition(1));
            Shadows.shadowOf(options).clickOnItem(choice);
            android.net.Uri expected=android.net.Uri.parse(dialog.items.get(i).getString("uri"));
            assertEquals(java.util.Collections.singletonList(expected),screen.sent);
            assertEquals(1,screen.snapshot.size());
            assertSame(dialog.items.get(i),screen.snapshot.get(expected));
            assertEquals(choice==1,screen.wechat);
            assertEquals(java.util.Collections.singleton(first),screen.selected.keySet());
        }
    }

    public static class ReturningActivity extends Main {
        int reads;
        boolean focused;
        android.content.ClipData clip;
        final java.util.List<String> started=new java.util.ArrayList<>();
        @Override boolean foregroundWindow(){return focused;}
        @Override android.content.ClipData readClip(){reads++;return clip;}
        @Override void loadPage(String link){started.add(link);}
        void returned(String link){
            clip=android.content.ClipData.newPlainText("",link);
            focused=true;checkClip=true;onWindowFocusChanged(true);
        }
        void completed(){
            closeWeb();finishPageTask(false);wasBusy=true;
            Transfer.status="已存入 App 1 项";update.run();drain();
        }
    }
    @Test public void playbackSurfaceAcceptsTapsButNotDragsOrCancellation(){
        int[] taps={0};
        View view=Main.playbackTarget(RuntimeEnvironment.getApplication(),()->taps[0]++);
        view.layout(0,0,720,1600);
        for(int n=0;n<5;n++){
            long t=1000L*n;
            float x=n==0?10:350,y=n==0?12:800;
            view.dispatchTouchEvent(MotionEvent.obtain(t,t,MotionEvent.ACTION_DOWN,x,y,0));
            if(n==2)view.dispatchTouchEvent(MotionEvent.obtain(t,t+30,MotionEvent.ACTION_MOVE,x+140,y,0));
            if(n==3)view.dispatchTouchEvent(MotionEvent.obtain(t,t+30,MotionEvent.ACTION_MOVE,x,y-180,0));
            view.dispatchTouchEvent(MotionEvent.obtain(t,t+100,n==4?MotionEvent.ACTION_CANCEL:MotionEvent.ACTION_UP,x,y,0));
            assertEquals(Math.min(n+1,2),taps[0]);
        }
    }
    @Test public void previewHeaderReturnsToGalleryAndSharesOnRight()throws Exception{
        try(var controller=Robolectric.buildActivity(Main.class).setup()){
            Main a=controller.get();
            android.net.Uri uri=android.net.Uri.parse("content://media/images/1");
            JSONObject item=a.db.record("work","1p",uri,false,0,null);
            Main.PreviewDialog dialog=a.new PreviewDialog(uri,item);
            dialog.addPreviewHeader();
            ImageButton back=(ImageButton)dialog.content.getChildAt(0);
            assertEquals("返回作品库",back.getContentDescription());
            assertNull(back.getBackground());
            assertEquals(Gravity.START|Gravity.TOP,((FrameLayout.LayoutParams)back.getLayoutParams()).gravity);
            View share=find(dialog.content,"分享");
            assertEquals(Gravity.END|Gravity.TOP,((FrameLayout.LayoutParams)share.getLayoutParams()).gravity);
            assertNull(find(dialog.content,"退出预览"));
            back.performClick();
            assertEquals("分享",a.page);
            assertFalse(a.selecting);
            assertEquals("作品库",a.count.getText().toString());
        }
    }
    @Test public void sliderPausesDuringDragAndPreservesPausedState(){
        Main screen=Robolectric.buildActivity(Main.class).setup().get();
        class Fake extends Main.PreviewVideo{
            boolean running=true;
            Fake(){super(screen);}
            @Override public boolean isPlaying(){return running;}
            @Override public void pause(){running=false;}
            @Override public void start(){running=true;}
        }
        Fake video=new Fake();
        video.scrubTouch(MotionEvent.ACTION_DOWN);
        assertFalse(video.running);
        video.scrubTouch(MotionEvent.ACTION_MOVE);
        assertFalse(video.running);
        video.scrubTouch(MotionEvent.ACTION_UP);
        assertTrue(video.running);
        video.pause();
        video.scrubTouch(MotionEvent.ACTION_DOWN);
        video.scrubTouch(MotionEvent.ACTION_UP);
        assertFalse(video.running);
    }
    @Test public void previewControlsOnlyForRegularVideos()throws Exception{
        JSONObject item=new JSONObject().put("id","1p").put("video",false).put("edition","live-original");
        assertFalse(Main.showsPreviewControls(item));
        assertFalse(Main.showsPreviewControls(new JSONObject().put("id","12m").put("video",true)));
        assertTrue(Main.showsPreviewControls(new JSONObject().put("id","1v").put("video",true)));
        assertTrue(Main.showsPreviewControls(new JSONObject().put("video",true)));
    }
    @Test public void videoTapsToggleOnlyTheCurrentSettledPlayer()throws Exception{
        Main screen=Robolectric.buildActivity(Main.class).setup().get();
        Main.PreviewDialog dialog=screen.new PreviewDialog(android.net.Uri.parse("doucun://recent/test"),new JSONObject());
        class Fake extends VideoView{
            boolean running=true;
            Fake(){super(screen);}
            @Override public boolean isPlaying(){return running;}
            @Override public void pause(){running=false;}
            @Override public void start(){running=true;}
        }
        Fake video=new Fake();
        dialog.player=video;
        dialog.togglePlayback(video,dialog.generation);
        assertFalse(video.running);
        dialog.settling=true;
        dialog.togglePlayback(video,dialog.generation);
        assertFalse(video.running);
        dialog.settling=false;
        dialog.togglePlayback(video,dialog.generation-1);
        assertFalse(video.running);
        dialog.togglePlayback(video,dialog.generation);
        assertTrue(video.running);
    }
    @Test public void dismissesBothWaysButNotOnPageSwipesOrShortDrags(){
        assertTrue(Main.dismissPreview(10,-110,60,420));
        assertTrue(Main.dismissPreview(-5,110,60,420));
        assertTrue(Main.dismissPreview(5,65,60,145));
        assertFalse(Main.dismissPreview(8,-65,60,400));
        assertFalse(Main.dismissPreview(100,100,60,130));
        assertFalse(Main.dismissPreview(-160,90,60,120));
        assertFalse(Main.dismissPreview(0,20,60,120));
    }
    @Test public void pagerSnapsBackAtEdgesAndOnShortSlowDrags(){
        assertEquals(0,Main.pageStep(0,3,150,0,400,48,300));
        assertEquals(0,Main.pageStep(2,3,-150,0,400,48,300));
        assertEquals(0,Main.pageStep(1,3,60,0,400,48,300));
        assertEquals(-1,Main.pageStep(1,3,60,0,400,48,150));
        assertEquals(1,Main.pageStep(1,3,-120,0,400,48,400));
        assertEquals(0,Main.pageStep(1,3,-120,120,400,48,400));
    }
    @Test public void previewNeedsIntentionalHorizontalDrag(){
        assertEquals(1,Main.previewStep(-80,20,48));
        assertEquals(-1,Main.previewStep(80,-20,48));
        assertEquals(0,Main.previewStep(40,0,48));
        assertEquals(0,Main.previewStep(80,90,48));
    }
    @Test public void videoPreviewUsesMediaAudio(){
        android.media.AudioAttributes audio=Main.previewAudio();
        assertEquals(android.media.AudioAttributes.USAGE_MEDIA,audio.getUsage());
        assertEquals(android.media.AudioAttributes.CONTENT_TYPE_MOVIE,audio.getContentType());
    }
    @Test public void keyboardPreviewRequiresTapAndOnlyDownloadsSingleDouyinLink(){
        try(var controller=Robolectric.buildActivity(ReturningActivity.class).setup()){
            ReturningActivity a=controller.get();
            a.db.p.edit().putBoolean("auto",false).apply();
            a.clip=android.content.ClipData.newPlainText("","普通文字");
            a.input.performClick();assertTrue(a.started.isEmpty());
            a.suggestion.performClick();assertEquals("普通文字",a.input.getText().toString());
            assertTrue(a.started.isEmpty());
            String url="https://v.douyin.com/Example/";
            a.clip=android.content.ClipData.newPlainText("","复制分享 "+url);
            a.input.performClick();assertTrue(a.started.isEmpty());
            assertEquals("复制分享 "+url,a.suggestion.getText().toString());
            a.suggestion.performClick();
            assertEquals(java.util.Collections.singletonList(url),a.started);
            assertEquals(View.GONE,a.suggestion.getVisibility());
        }
    }
    @Test public void returningToSettingsRunsQueueAndPreservesHomeDraft(){
        try(var controller=Robolectric.buildActivity(ReturningActivity.class).setup()){
            ReturningActivity a=controller.get();
            String first="https://v.douyin.com/First/",second="https://v.douyin.com/Second/";
            a.input.setText("未提交的草稿");a.show("保存设置");
            a.returned("分享 "+first);a.onWindowFocusChanged(true);
            assertEquals(1,a.reads);assertEquals(java.util.Collections.singletonList(first),a.started);
            assertEquals("保存设置",a.page);assertNull(a.input);
            a.returned(second);assertEquals(1,a.downloads.count());
            a.completed();assertEquals(java.util.Arrays.asList(first,second),a.started);
            assertEquals("保存设置",a.page);
            a.completed();a.returned(second);
            assertEquals(2,a.started.size());
            a.show("主页");assertEquals("未提交的草稿",a.input.getText().toString());
        }
    }
    private void touch(Main.GalleryScroll scroll,int action,int index,int elapsed){
        View cell=scroll.grid.getChildAt(index);
        float x=scroll.grid.getLeft()+cell.getLeft()+cell.getWidth()/2f;
        float y=scroll.grid.getTop()+cell.getTop()+cell.getHeight()/2f-scroll.getScrollY();
        MotionEvent e=MotionEvent.obtain(100,100+elapsed,action,x,y,0);
        try{scroll.dispatchTouchEvent(e);}finally{e.recycle();}
    }
    @Test public void swipeSelectsInOrderAcrossRowsAndRestoresOnBacktrack() throws Exception {
        try(var controller=Robolectric.buildActivity(Main.class).setup()){
            Main a=controller.get();
            for(int i=0;i<6;i++)a.db.record("item"+i,"1p",
                android.net.Uri.parse("content://media/images/"+i),i%2==0,0,null);
            a.openGallery(true);
            Main.GalleryScroll scroll=(Main.GalleryScroll)a.body.getParent();
            int exact=View.MeasureSpec.EXACTLY;
            scroll.measure(View.MeasureSpec.makeMeasureSpec(a.dp(360),exact),
                View.MeasureSpec.makeMeasureSpec(a.dp(600),exact));
            scroll.layout(0,0,a.dp(360),a.dp(600));
            touch(scroll,MotionEvent.ACTION_DOWN,0,0);
            touch(scroll,MotionEvent.ACTION_MOVE,2,40);
            touch(scroll,MotionEvent.ACTION_MOVE,5,80);
            assertEquals(6,a.selected.size());
            touch(scroll,MotionEvent.ACTION_MOVE,3,120);
            touch(scroll,MotionEvent.ACTION_UP,3,140);
            assertEquals(4,a.selected.size());
            for(int i=0;i<4;i++)assertEquals(String.valueOf(i+1),a.marks.get(scroll.tile(i).source).getText().toString());
            touch(scroll,MotionEvent.ACTION_DOWN,2,0);
            touch(scroll,MotionEvent.ACTION_MOVE,0,60);
            touch(scroll,MotionEvent.ACTION_UP,0,90);
            assertEquals(java.util.Collections.singleton(scroll.tile(3).source),a.selected.keySet());
            touch(scroll,MotionEvent.ACTION_DOWN,0,0);
            touch(scroll,MotionEvent.ACTION_MOVE,3,50);
            touch(scroll,MotionEvent.ACTION_UP,4,90);
            assertEquals(java.util.Collections.singleton(scroll.tile(3).source),a.selected.keySet());
        }
    }
    @Test public void returningToShareRefreshesListAndKeepsSelection()throws Exception{
        try(var controller=Robolectric.buildActivity(ReturningActivity.class).setup()){
            ReturningActivity a=controller.get();
            android.net.Uri previous=android.net.Uri.parse("content://media/images/1");
            a.db.record("first","1p",previous,false,0,null);
            a.openGallery(true);
            ((Main.GalleryScroll)a.body.getParent()).grid.getChildAt(0).performClick();
            a.returned("https://v.douyin.com/Next/");
            assertTrue(a.loading);assertEquals("分享",a.page);assertEquals(1,a.selected.size());
            a.db.record("second","1p",android.net.Uri.parse("content://media/images/2"),false,0,null);
            a.completed();
            assertEquals("分享",a.page);assertEquals(2,a.marks.size());
            assertEquals("1",a.marks.get(previous).getText().toString());
            assertEquals(1,a.selected.size());
            a.returned("https://v.douyin.com/Fail/");
            a.failure("模拟失败");
            assertEquals("分享",a.page);assertEquals(1,a.downloads.errors().size());
            assertEquals(1,a.selected.size());
        }
    }
    @Test public void returningNeedsFocusAndIgnoresLegacyOffSwitch(){
        try(var controller=Robolectric.buildActivity(ReturningActivity.class).setup()){
            ReturningActivity a=controller.get();
            a.show("设置");a.db.p.edit().putBoolean("auto",false).apply();
            a.focused=false;a.checkClip=true;a.drain();assertEquals(0,a.reads);
            a.focused=true;a.resumed=false;a.drain();assertEquals(0,a.reads);
            a.resumed=true;a.returned("普通文本");assertTrue(a.started.isEmpty());
            a.returned("https://invalid.example/path");assertTrue(a.started.isEmpty());
            a.returned("https://v.douyin.com/First/");assertEquals(1,a.started.size());
            a.show("主页");assertFalse(a.input.isEnabled());a.progressAction();assertFalse(a.loading);
        }
    }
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
    @Test public void queueHeaderShowsOnlyWaitingCountEvenWithFailures(){
        try(var controller=Robolectric.buildActivity(Main.class).setup()){
            Main a=controller.get();
            a.downloads.finish("https://v.douyin.com/Failed/",true);
            a.queueStatus();
            assertEquals(View.VISIBLE,a.queueButton.getVisibility());
            assertEquals("下载队列 · 等待 0 条  ›",a.queueButton.getText().toString());
            assertTrue(a.downloads.offer("https://v.douyin.com/Waiting/",""));
            a.queueStatus();
            assertEquals("下载队列 · 等待 1 条  ›",a.queueButton.getText().toString());
            assertEquals(1,a.downloads.errors().size());
            a.downloads.retryAll();a.queueStatus();
            assertEquals("下载队列 · 等待 2 条  ›",a.queueButton.getText().toString());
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
            Main a=controller.get();a.show("作品库");layout(a);
            assertNotNull(find(a.body,"缓存保留时间"));
            assertNotNull(find(a.body,"15 天"));
            assertNotNull(find(a.body,"缓存上限"));
            assertNotNull(find(a.body,"1 GB"));
            assertNotNull(find(a.body,"缓存占用"));
            assertNull(find(a.body,"清除所有缓存"));
            assertNull(find(a.body,"清空最近记录与缓存"));
            View clear=find(a.body,"清除记录与缓存");
            assertNotNull(clear);
            assertTrue(((View)clear.getParent()).performClick());
            android.app.AlertDialog dialog=org.robolectric.shadows.ShadowAlertDialog.getLatestAlertDialog();
            assertTrue(dialog.isShowing());
            assertEquals("确认清除",dialog.getButton(android.app.AlertDialog.BUTTON_POSITIVE).getText().toString());
            dialog.cancel();
            assertFalse(dialog.isShowing());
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
            assertNotNull(a.body.findViewWithTag("分享内容"));
            a.show("分享");layout(a);
            assertEquals(View.GONE,a.albumHint.getVisibility());
            assertEquals("删除",a.deleteLocal.getContentDescription().toString());assertFalse(a.deleteLocal.isEnabled());
            assertEquals("保存到本地",a.saveLocal.getContentDescription().toString());
            assertSame(a.send.getParent(),a.saveLocal.getParent());
            for(ImageButton button:new ImageButton[]{a.saveLocal,a.deleteLocal,a.send}){
                android.graphics.drawable.GradientDrawable glass=(android.graphics.drawable.GradientDrawable)button.getBackground();
                for(int stop:glass.getColors())assertTrue(android.graphics.Color.alpha(stop)<255);
            }
            assertFalse(a.saveLocal.isEnabled());assertFalse(a.send.isEnabled());
            a.selected.put(android.net.Uri.parse("doucun://recent/item"),new JSONObject().put("cache","sample"));
            a.mark();
            assertTrue(a.deleteLocal.isEnabled());assertTrue(a.saveLocal.isEnabled());assertTrue(a.send.isEnabled());
        }
    }
    @Test public void terracottaDefaultAndLegacyTones(){
        try(var controller=Robolectric.buildActivity(Main.class).setup()){
            Main a=controller.get();
            assertEquals(0xffc47553,a.themeColor);
            assertEquals("陶土",Main.tones[a.toneIndex()]);
            assertEquals(18,Main.tones.length);
            for(int i=0;i<Main.tones.length;i++){
                a.db.p.edit().putInt("tone",i).apply();
                a.show("主页");
                assertEquals(Main.palette[i],a.themeColor);
                for(String tag:new String[]{"下载视频","分享内容"}){
                    ImageButton icon=a.body.findViewWithTag(tag);
                    assertNull(icon.getBackground());
                    assertEquals(a.accent,icon.getImageTintList().getDefaultColor());
                }
                assertEquals(Main.darkInk[i],a.accent);
                float base=android.graphics.Color.valueOf(a.themeColor).luminance()+.05f;
                assertTrue((a.themeInk==android.graphics.Color.BLACK?base/.05f:1.05f/base)>=4.5f);
                assertTrue(1.05f/(android.graphics.Color.valueOf(Main.lightInk[i]).luminance()+.05f)>=4.5f);
                assertTrue((android.graphics.Color.valueOf(Main.darkInk[i]).luminance()+.05f)/.07f>=4.5f);
            }
            a.db.p.edit().putInt("tone",0).putInt("mode",1).apply();
            a.show("主页");assertEquals(0xff28645c,a.themeColor);
            a.db.p.edit().putInt("tone",999).apply();
            a.show("主页");assertEquals(0xffc47553,a.themeColor);
        }
    }
    @Test public void settingsAndHome(){
        try(var controller=Robolectric.buildActivity(Main.class).setup()){
            Main a=controller.get();
            layout(a);
            assertNotNull(((View)find(a.body,"删除所有内容").getParent()).getBackground());
            assertNotNull(((View)find(a.body,"作品库").getParent().getParent()).getBackground());
            TextView recent=(TextView)find(a.body,"作品库");
            assertTrue(((View)recent.getParent()).isClickable());
            android.graphics.Rect glyph=new android.graphics.Rect();
            recent.getPaint().getTextBounds("作",0,1,glyph);
            assertEquals(a.dp(2)+8+a.dp(1),recent.getX()+glyph.left,0.5f);
            View recentArrow=((ViewGroup)recent.getParent()).getChildAt(1);
            assertEquals(recent.getTextSize()*.48f,recentArrow.getHeight(),0.5f);
            recent.getPaint().getTextBounds("作品库",0,"作品库".length(),glyph);
            float center=recent.getY()+(glyph.isEmpty()?recent.getHeight()/2f:recent.getBaseline()+glyph.exactCenterY());
            assertEquals(center+a.dp(1)+1,recentArrow.getY()+recentArrow.getHeight()/2f,0.01f);
            TextView removal=(TextView)find(a.body,"删除所有内容");
            View trash=((ViewGroup)removal.getParent()).getChildAt(0);
            assertEquals(recent.getTextSize(),removal.getTextSize(),0.5f);
            assertEquals(trash.getY()+trash.getHeight()/2f,removal.getY()+removal.getHeight()/2f,1f);
            assertEquals(recent.getTextSize(),((TextView)find(a.body,"粘贴")).getTextSize(),0.5f);
            assertEquals(android.util.TypedValue.applyDimension(android.util.TypedValue.COMPLEX_UNIT_SP,46f/3,a.getResources().getDisplayMetrics()),recent.getTextSize(),0.5f);
            assertNotNull(find(a.body,"同时删除 App 缓存和手机相册中的下载内容"));
            View inputBar=(View)a.input.getParent();
            android.graphics.drawable.GradientDrawable background=(android.graphics.drawable.GradientDrawable)inputBar.getBackground();
            assertTrue(background.getCornerRadius()>=inputBar.getHeight()/2f);
            for(String title:new String[]{"下载视频","分享内容"}){
                assertNull(find(a.body,title));
                ImageButton icon=a.body.findViewWithTag(title);
                View action=(View)icon.getParent();
                assertTrue(action.getBackground() instanceof android.graphics.drawable.GradientDrawable);
                assertTrue(((android.graphics.drawable.GradientDrawable)action.getBackground()).getCornerRadius()>=action.getHeight()/2f);
                assertTrue(action.isClickable());
                View strip=(View)action.getParent();
                assertNull(strip.getBackground());
                ViewGroup row=(ViewGroup)strip;
                assertEquals(a.dp(12),row.getChildAt(2).getLeft()-row.getChildAt(0).getRight());
                assertTrue(Math.abs(row.getChildAt(0).getWidth()-row.getChildAt(2).getWidth())<=1);
                assertSame(a.body.findViewWithTag("下载视频").getParent().getParent(),strip);
                String expected=title.equals("下载视频")?"保存":"分享";
                assertEquals(expected,icon.getContentDescription());
                TextView caption=(TextView)((ViewGroup)icon.getParent()).getChildAt(1);
                assertEquals(expected,caption.getText().toString());
                assertTrue(caption.isClickable());
                int glyphBottom=icon.getBottom()-icon.getPaddingBottom();
                assertEquals(a.dp(7),caption.getTop()+caption.getPaddingTop()-glyphBottom);
                assertTrue(Math.abs(icon.getLeft()+icon.getWidth()/2-caption.getWidth()/2)<=1);
                assertEquals(Gravity.CENTER,caption.getGravity() & Gravity.CENTER);
                assertNotNull(icon.getDrawable());assertTrue(icon.isClickable());
                assertEquals(a.dp(48),icon.getHeight());
                assertEquals(a.dp(48),icon.getWidth());
                assertEquals(a.dp(20),icon.getWidth()-icon.getPaddingLeft()-icon.getPaddingRight());
                assertEquals(a.dp(20),icon.getHeight()-icon.getPaddingTop()-icon.getPaddingBottom());
            }
            String[] check={"图片和视频自动存入手机相册","显示模式","显示作品库","自动记录失败","设置软件权限"};
            for(int n=0;n<check.length;n++){
                a.show("设置");layout(a);
                assertNull(find(a.body,"实况照片 ›"));
                View tile=(View)find(a.body,a.topics[n]+" ›").getParent();
                assertTrue(tile.getHeight()>=a.dp(140)&&tile.getWidth()>0);
                View first=(View)find(a.body,"保存设置 ›").getParent();
                assertTrue(Math.abs(tile.getWidth()-first.getWidth())<=1);
                assertEquals(n%2==0?0:2,((ViewGroup)tile.getParent()).indexOfChild(tile));
                assertTrue(tile.performClick());layout(a);
                assertEquals(a.topics[n],a.page);
                if(n==1){
                    assertEquals("外观",a.page);
                    assertNull(find(a.body,"保存与选择触感反馈"));
                    assertNotNull(find(a.body,"主题色"));
                }
                assertTrue(find(a.body,check[n]).getHeight()>0);
            }
            a.show("保存设置");
            for(String option:new String[]{"同时保存动态片段","优先合成动态照片"})
                assertNotNull(find(a.body,option));
            assertNull(find(a.body,"动态 WebP 转 GIF"));
            assertNull(find(a.body,"自动归类到 DouCun 相簿"));
            assertNull(find(a.body,"自动将保存到手机"));
            assertTrue(new Store(a).on("autoAlbumVideos"));
            find(a.body,"图片和视频自动存入手机相册").performClick();
            assertFalse(new Store(a).on("autoAlbumVideos"));
            assertNull(find(a.body,"回到 App 时自动下载"));
            assertNull(find(a.body,"重复保存提醒"));
            assertNull(find(a.body,"智能 DNS 容灾"));
            for(String hidden:new String[]{"后台下载","通知栏与锁屏进度","保存完成通知","系统通知设置","网页解析期间请保持前台"})
                assertNull(find(a.body,hidden));
            assertNull(find(a.body,"原生请求优先使用系统 DNS"));
        }
    }
}

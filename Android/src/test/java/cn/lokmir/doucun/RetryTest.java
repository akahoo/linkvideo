package cn.lokmir.doucun;

import java.io.*;
import java.util.*;
import org.json.*;
import org.junit.*;
import org.junit.runner.RunWith;
import org.robolectric.RobolectricTestRunner;
import org.robolectric.annotation.Config;
import static org.junit.Assert.*;

@RunWith(RobolectricTestRunner.class)
@Config(sdk=34)
public class RetryTest {
    static class Failing extends Transfer {
        final List<String> calls=new ArrayList<>();
        public File getCacheDir(){return new File(System.getProperty("java.io.tmpdir"));}
        @Override void download(String raw,File file,boolean video,boolean speculative,PartialVideo partial)throws IOException{
            calls.add(raw);
            redirectIssue=video;
            throw new Problem("fixture");
        }
    }
    @Before @After public void reset(){
        Transfer.stop=false;Transfer.videoAttempts=0;Transfer.work="";Transfer.referer="";
    }
    @Test public void oneStartVisitsThreeLinesThenStops()throws Exception{
        String entry="https://aweme.snssdk.com/aweme/v1/play/?line=0&video_id=test";
        Failing service=new Failing();
        Transfer.work="1234567890123";Transfer.referer="https://www.douyin.com/video/"+Transfer.work;
        JSONObject task=Parser.item("1v",true,new JSONArray().put(entry)).put("standalone",true);
        try{service.save(task);fail();}catch(Transfer.Problem expected){}
        assertEquals(Arrays.asList(entry,entry.replace("line=0","line=1"),entry.replace("line=0","line=2")),service.calls);
        assertEquals(3,Transfer.videoAttempts);
    }
    @Test public void refreshAndPrefetchCannotRestartTheBudget()throws Exception{
        JSONArray urls=new JSONArray();
        for(int i=1;i<=5;i++)urls.put("https://v"+i+".douyinvod.com/fixture.mp4");
        Failing video=new Failing();
        Transfer.videoAttempts=1;
        JSONObject renewed=Parser.item("1v",true,urls).put("standalone",true).put("renewed",true);
        try{video.save(renewed);fail();}catch(Transfer.Problem expected){}
        assertEquals(2,video.calls.size());
        assertEquals(3,Transfer.videoAttempts);
        Failing images=new Failing();
        try{images.save(Parser.item("1p",false,urls),null,true);fail();}catch(Transfer.Problem expected){}
        assertEquals(2,images.calls.size());
        assertEquals(3,images.fileAttempts);
    }
}

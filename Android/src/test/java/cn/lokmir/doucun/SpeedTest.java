package cn.lokmir.doucun;

import java.io.*;
import java.nio.file.Files;
import java.util.concurrent.*;
import org.junit.Test;
import org.json.*;
import static org.junit.Assert.*;

public class SpeedTest {
    @Test public void fastPathRequiresCompletedStandaloneVideoOfSameWork()throws Exception{
        String id="1234567890123456789";
        JSONObject page=new JSONObject().put("page","https://www.douyin.com/video/"+id).put("hasCapturedWorkResponse",true);
        JSONArray tasks=new JSONArray().put(Parser.item("1v",true,new JSONArray().put("https://v3.douyinvod.com/hash/video/clip/")).put("standalone",true));
        assertNotNull(Tasks.stableVideo(page,tasks,id));
        assertNull(Tasks.stableVideo(page,tasks,id+"1"));
        for(String flag:new String[]{"workResponsePending","hasStructuredAlbum","hasStructuredImages"}){
            assertNull(Tasks.stableVideo(page.put(flag,true),tasks,id));
            page.remove(flag);
        }
        assertNull(Tasks.stableVideo(page.put("hasCapturedWorkResponse",false),tasks,id));
    }
    @Test public void onlyExactStrongRepresentationCanResume(){
        PartialVideo v=new PartialVideo();
        for(String invalid:new String[]{null,"W/\"abc\"","unquoted","\"x\ny\""}){
            v.begin(invalid,100,null);
            assertNull(v.validator(10));
        }
        v.begin("\"abc\"",100,"gzip");
        assertNull(v.validator(10));
        v.begin("\"abc\"",100,null);
        assertNull(v.validator(0));assertNull(v.validator(100));
        assertTrue(v.matches(10,"\"abc\"","bytes 10-99/100",90,"identity"));
        assertFalse(v.matches(10,"\"def\"","bytes 10-99/100",90,null));
        assertFalse(v.matches(10,"\"abc\"","bytes 0-89/100",90,null));
        assertFalse(v.matches(10,"\"abc\"","bytes 10-99/100",89,null));
        assertFalse(v.matches(10,"\"abc\"","bytes 10-99/100",90,"gzip"));
        v.reset();assertNull(v.validator(10));
    }
    @Test public void overlapWithoutOutOfOrderCommit()throws Exception{
        File root=Files.createTempDirectory("batch").toFile();
        CountDownLatch ready=new CountDownLatch(1),release=new CountDownLatch(1);
        try(ImageAhead worker=new ImageAhead()){
            worker.start(2,root,f->{
                ready.countDown();
                try{if(!release.await(3,TimeUnit.SECONDS))throw new IOException();}
                catch(InterruptedException e){throw new IOException(e);}
                Files.write(f.toPath(),new byte[]{2});
            });
            assertTrue(ready.await(3,TimeUnit.SECONDS));
            worker.start(3,root,f->{throw new AssertionError();});
            release.countDown();
            File second=worker.take(2);
            assertArrayEquals(new byte[]{2},Files.readAllBytes(second.toPath()));
            assertTrue(second.delete());
            worker.start(3,root,f->{});
            assertNull(worker.take(4));
            worker.start(5,root,f->{});
        }finally{release.countDown();}
        assertTrue(root.delete());
    }
    @Test public void failedLookaheadDeletesPartialAndFallsBackToSerial()throws Exception{
        File root=Files.createTempDirectory("failed").toFile();
        try(ImageAhead worker=new ImageAhead()){
            worker.start(2,root,f->{throw new IOException();});
            assertNull(worker.take(2));
            worker.start(3,root,f->{});
            assertNull(worker.take(3));
        }
        assertTrue(root.delete());
    }
}
